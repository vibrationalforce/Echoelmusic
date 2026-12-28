import Foundation

/// A projected, articulated figure. Coordinates are relative to the centre of the frame,
/// y down. Draw paths in order at min(width / 800, height / 1080) pixels per unit.
/// Both the blocking monitor and the movie use this geometry, including the camera.
public enum AvatarScene {
    public typealias Point = SIMD2<Double>

    public struct Path: Sendable, Equatable {
        public let points: [Point]
        public let rgb: Int
        public let alpha: Double
        /// Zero fills a closed face. Positive widths stroke an open path.
        public let width: Double
    }

    public static func paths(for stage: AvatarStage, at moment: AvatarStage.Moment) -> [Path] {
        guard stage.enabled, stage.shots.count == 4, (0...100).contains(stage.strength) else { return [] }
        var rig = Rig(stage: stage, time: moment)
        rig.perform()
        return rig.paths
    }

    /// Orbit the same pose for inspection without altering the shot, timing,
    /// saved camera or cache key. Keep the front-facing cutouts in view.
    public static func inspection(_ stage: AvatarStage, at moment: AvatarStage.Moment, degrees: Double) -> [Path] {
        guard stage.enabled, stage.isValid, degrees.isFinite else { return [] }
        var rig = Rig(stage: stage, time: moment)
        rig.angle = min(70, max(-70, degrees)) * .pi / 180
        rig.perform()
        return rig.paths
    }

    /// Rehearse all 3^4 edits, including the cut back to the opening. Prefer short
    /// horizontal eye-line jumps and keep the helmet in frame. A musician can
    /// replace any take. This evaluates framing, never the meaning of the notes.
    public static func suggestedCut(_ stage: AvatarStage, shape: VideoExportPlan.Shape) -> AvatarStage {
        guard stage.enabled, stage.isValid else { return stage }
        let scale = min(Double(shape.width) / 800, Double(shape.height) / 1080)
        let halfWidth = Double(shape.width) / (2 * scale)
        struct Viewpoint {
            var start: Double
            var end: Double
            var crop: Double
        }
        let takes = AvatarStage.Take.allCases
        let board = stage.shots.indices.map { index in
            takes.map { take -> Viewpoint in
                var candidate = stage
                candidate.shots[index].take = take
                var pose = Viewpoint(start: 0, end: 0, crop: 0)
                for sample in 0...8 {
                    let fraction = min(0.99999, Double(sample) / 8)
                    let time = AvatarStage.Moment(progress: (Double(index) + fraction) / 4, beat: 0, level: 0.6)
                    let rig = Rig(stage: candidate, time: time)
                    let centre = rig.project(rig.body.head).x
                    if sample == 0 { pose.start = centre }
                    if sample == 8 { pose.end = centre }
                    pose.crop += max(0, abs(centre) + 78 * rig.zoom - halfWidth * 0.9)
                }
                return pose
            }
        }
        var best = Double.infinity
        var result = stage
        for code in 0..<81 {
            let pick = [code % 3, (code / 3) % 3, (code / 9) % 3, code / 27]
            var cost = 0.0
            for i in pick.indices {
                let j = (i + 1) % 4
                let here = board[i][pick[i]]
                let next = board[j][pick[j]]
                cost += abs(here.end - next.start) + 4 * here.crop
                if pick[i] == pick[j] { cost += 12 }
            }
            if cost < best {
                best = cost
                for i in pick.indices { result.shots[i].take = takes[pick[i]] }
            }
        }
        return result
    }

    private typealias V = SIMD3<Double>

    private struct Rig {
        let shot: AvatarStage.Shot
        let performer: AvatarStage.Performer
        let light: Int
        let edge: Int
        let mid: Int
        let accent: Int
        let dark = 0x091426
        let black = 0x030916
        let ice = 0xe9ffff
        var angle: Double
        var zoom: Double
        let focusY: Double
        let bar: Double
        let beat: Double
        let drive: Double
        let energy: Double
        let motion: Point
        let pan: Point
        var paths: [Path] = []

        init(stage: AvatarStage, time: AvatarStage.Moment) {
            shot = stage.shots[time.index]
            performer = stage.performer
            switch performer {
            case .tide: (light, edge, mid, accent) = (0x80fff4, 0x278fb0, 0x164264, 0xffb36e)
            case .ember: (light, edge, mid, accent) = (0xffd69a, 0xea684c, 0x722e48, 0x8affef)
            // Large moving slices overlap in close-ups. Keep the warm faces
            // out of saturated red and use smaller luminance steps at their edges.
            case .stack: (light, edge, mid, accent) = (0x62bbbe, 0x2d788c, 0x17496c, 0xb5ab71)
            case .prism: (light, edge, mid, accent) = (0xffb8fa, 0x9878e8, 0x463373, 0xffefad)
            }
            let take = shot.take == .a ? 0.0 : (shot.take == .b ? 1.0 : -1.0)
            let t = time.phase * time.phase * (3 - 2 * time.phase)
            let yaw = take * 0.28
            switch shot.camera {
            case .wide: (angle, zoom, focusY) = (yaw - 0.12, 0.96, 0)
            case .arc: (angle, zoom, focusY) = (yaw + (t - 0.5) * 1.42, 1.04, -34)
            case .portrait: (angle, zoom, focusY) = (yaw + 0.22 * (t - 0.5), 2.45 + t * 0.38, -251)
            case .push: (angle, zoom, focusY) = (yaw + 0.28 * (1 - t), 1.0 + 0.78 * t, -180 * t)
            }
            zoom *= time.cameraScale
            drive = Double(stage.strength) / 100
            let offset = (shot.track?.displacement(at: time.phase) ?? .zero) * drive
            motion = offset
            pan = shot.track?.target == .camera ? Point(-128 * offset.x, -96 * offset.y) : .zero
            energy = time.level * drive
            bar = time.bars * 2 * .pi + take * .pi / 2
            // Reduce screen-space excursions in close-ups. The pulse still
            // drives the joints, while the bar carries large gestures.
            let beatScale = shot.camera == .portrait ? 0.13 : (shot.camera == .push ? 0.56 : 0.82)
            beat = (0.5 + 0.5 * cos(time.beat * 2 * .pi)) * drive * beatScale
            paths.reserveCapacity(200)
        }

        func project(_ v: V) -> Point {
            let x = cos(angle) * v.x + sin(angle) * v.z
            let z = cos(angle) * v.z - sin(angle) * v.x
            let scale = zoom * 1650 / max(900, 1650 - z)
            return Point(x * scale, (v.y - focusY + z * 0.055) * scale) + pan
        }

        mutating func line(_ p: [Point], _ rgb: Int, _ width: Double = 0, _ opacity: Double = 1) {
            paths.append(Path(points: p, rgb: rgb, alpha: opacity, width: width * zoom))
        }

        mutating func oval(_ p: Point, _ rx: Double, _ ry: Double, _ color: Int,
                           _ width: Double = 0, _ opacity: Double = 1) {
            let points = (0...32).map { i -> Point in
                let t = Double(i) * .pi / 16
                return p + Point(rx * cos(t), ry * sin(t)) * zoom
            }
            line(points, color, width, opacity)
        }

        // Draw seven pixel-cut slices from back to front in model space.
        // Taper both ends separately so foreshortening follows the solved rig.
        mutating func stackLink(_ a: V, _ b: V, _ r: Double, _ s: Double, bright: Bool) {
            let axis = b - a
            let length = max(0.001, hypot(axis.x, axis.y))
            let across = V(axis.y, -axis.x, 0) / length
            let along = V(axis.x, axis.y, 0) / length
            for i in -3...3 {
                let t = Double(i) * 0.3
                let slice = sqrt(1 - t * t)
                let start = a + V(0, 0, t * r)
                let end = b + V(0, 0, t * s)
                let u = across * (r * slice), v = across * (s * slice)
                let shoulder = along * min(10, length * 0.24)
                let tip = end + along * min(5, s * 0.3)
                let color: Int
                switch i {
                case -3, -2: color = black
                case -1: color = dark
                case 0: color = bright ? accent : mid
                case 1: color = bright ? 0x655e43 : edge
                case 2: color = bright ? 0x867c55 : mid
                default: color = bright ? 0x9b9567 : edge
                }
                let corners: [V] = [start - u * 0.65, start + u * 0.65, start + u * 0.65 + shoulder,
                               start + u + shoulder, end + v, tip + v * 0.6,
                               tip - v * 0.6, end - v, start - u + shoulder, start - u * 0.65 + shoulder]
                line(corners.map { project($0) }, color)
            }
        }

        mutating func stackHelmet(_ head: V, tilt: Double) {
            func layer(_ z: Double, _ width: Double, _ height: Double, _ color: Int) -> Path {
                let centre = head + V(z * tilt, 0, z)
                let corners = [Point(-1,-0.6), Point(-0.65,-0.6), Point(-0.65,-1), Point(0.65,-1),
                               Point(0.65,-0.6), Point(1,-0.6), Point(1,0.6), Point(0.65,0.6),
                               Point(0.65,1), Point(-0.65,1), Point(-0.65,0.6), Point(-1,0.6)]
                let face = corners.map { point in project(centre + V(point.x * width, point.y * height, 0)) }
                return Path(points: face, rgb: color, alpha: 1, width: 0)
            }
            for i in -4...4 {
                let scale = 1 - 0.025 * Double(i * i)
                let tint = i < -1 ? black : (i == 0 ? accent : (i.isMultiple(of: 2) ? mid : edge))
                let slice = layer(Double(i) * 12, 72 * scale, 74 * scale, tint)
                paths.append(slice)
            }
            let rim = layer(50, 56, 34, light)
            let visor = layer(54, 51, 29, black)
            paths.append(rim)
            paths.append(visor)
            let front = head + V(56 * tilt, 0, 56)
            for i in -3...3 {
                let c = front + V(Double(i) * 11, 0, 0)
                let h = 3 + energy * (9 + 7 * cos(Double(i) + bar * 2))
                line([project(c - V(0,h,0)), project(c + V(0,h,0))], i == 0 ? accent : light, 6)
            }
        }

        /// A tapered armoured link with a lit bevel, a dark bevel and a thin seam.
        mutating func link(_ a: V, _ b: V, _ r: Double, _ s: Double, bright: Bool = false) {
            if performer == .stack {
                stackLink(a, b, r, s, bright: bright)
                return
            }
            let u = project(a), v = project(b)
            let d = v - u
            let n = Point(d.y, -d.x) * (zoom / max(0.001, hypot(d.x, d.y)))
            let left = u - n * r, right = u + n * r, tip = v - n * s, end = v + n * s
            let ridge = u - n * (r * 0.23), shin = v + n * (s * 0.17)
            line([left, right, end, tip], black)
            line([left, ridge, shin, tip], bright ? edge : mid)
            line([ridge, right, end, shin], bright ? mid : dark)
            line([left, left + n * (r * 0.27), tip], bright ? ice : edge)
            line([left, right, end, tip, left], black, 2.2)
            line([right, end], bright ? light : edge, 1.3, 0.9)
            line([left + d * 0.18, ridge + d * 0.24, right + d * 0.14], black, 2.6)
            line([tip, shin, end], light, 1.6)
        }

        mutating func joint(_ p: V, _ r: Double) {
            let c = project(p)
            oval(c, r, r, black)
            oval(c, r * 0.78, r * 0.78, edge, 2)
            oval(c, r * 0.37, r * 0.37, light)
        }

        mutating func scenery(head: V, root: V) {
            let floor = project(V(0, 432, 0))
            oval(floor, 203, 21, black, 0, 0.54)
            for i in 0..<3 {
                let r = 178.0 + 40 * Double(i) + 10 * beat
                oval(floor, r, r * 0.109, i == 0 ? light : edge, i == 0 ? 2 : 1, 0.78)
            }
            switch shot.prop {
            case .none: break
            case .halo:
                let c = project(head + V(0, 0, -70))
                let radius = 134 + 14 * energy
                oval(c, radius, radius, black, 6, 0.7)
                oval(c, radius, radius, accent, 3.2)
                oval(c, radius + 12, radius + 12, light, 0.9, 0.8)
                for i in 0..<48 {
                    let t = Double(i) * .pi / 24 + bar / 8
                    let ray = Point(cos(t), sin(t)) * zoom
                    let length = i.isMultiple(of: 4) ? 14.0 : 4.0
                    line([c + ray * (radius + 18), c + ray * (radius + 18 + length)], accent, 1.8)
                }
            case .moons:
                for i in 0..<5 {
                    let t = bar * 0.5 + Double(i) * 2 * .pi / 5
                    let pos = project(head + V(132 * cos(t), 120 * sin(t), -45))
                    let radius = 8.0 + 5.0 * cos(t) + energy * 4
                    oval(pos, radius + 5, radius + 5, light, 1.2)
                    oval(pos, radius, radius, accent)
                    oval(pos + Point(3, -1) * zoom, radius * 0.9, radius * 0.9, dark)
                }
            case .ribbons:
                for i in 0..<14 {
                    var path: [Point] = []
                    for j in -40...40 {
                        let x = Double(j) / 40
                        let wave = sin(5 * x + bar + Double(i) * 0.15)
                        let y = root.y - 100 + (85 + 55 * energy) * wave + Double(i) * 8
                        path.append(project(V(x * 670, y, -120 + 70 * cos(4 * x + bar))))
                    }
                    line(path, i.isMultiple(of: 4) ? accent : light, i.isMultiple(of: 4) ? 2.6 : 1.2, 0.68)
                }
            }
        }

        mutating func helmet(_ head: V, tilt: Double) {
            let c = project(head)
            let gaze = sin(angle + tilt) * 23
            func p(_ x: Double, _ y: Double) -> Point { c + Point(x, y + x * 0.09 * tilt) * zoom }
            let outer = [p(-63,-28), p(-39,-64), p(12,-72), p(55,-48), p(67,-4),
                         p(48,44), p(gaze,72), p(-45,46), p(-65,8)]
            line(outer, black)
            line(outer + [outer[0]], light, 2.5)
            line([outer[0], outer[1], outer[2], p(gaze,-42), p(-54,-15)], edge)
            line([outer[2], outer[3], outer[4], p(gaze,-42)], mid)
            line([outer[0],outer[1],outer[2]], ice, 4)
            for side in [-1.0, 1.0] {
                let ear = p(side * 63, 1)
                oval(ear, 12, 25, black)
                oval(ear, 9, 20, edge, 2)
                line([p(side * 65, -12), p(side * 65, 12)], accent, 3)
                let fin = performer == .ember ? 95.0 : (performer == .prism ? 78.0 : 53.0)
                line([p(side * 50,-31), p(side * fin, -77), p(side * 62,-8)], mid)
                line([p(side * 50,-31), p(side * fin, -77)], light, 2.4)
                line([p(side * 56,12),p(side * 43,43),p(gaze,64),p(gaze + side * 21,29)], mid)
                line([p(side * 52,19),p(side * 41,39),p(gaze,62)], edge, 3)
            }
            let visor = [p(-57,-20),p(gaze,-34),p(57,-20),p(48,9),p(gaze,24),p(-48,9)]
            line(visor, dark)
            line(visor + [visor[0]], edge, 2)
            let eyes = [p(-46,-8),p(gaze,1),p(46,-8)]
            line(eyes, light, 13, 0.2)
            line(eyes, light, 5)
            line([p(gaze,-13),p(gaze+6,0),p(gaze,13),p(gaze-6,0)], ice)
            for i in -3...3 {
                let x = Double(i) * 5 + gaze
                let height = 1 + energy * (4 + 3 * cos(Double(i) + bar * 2))
                line([p(x,35-height),p(x,35+height)], accent, 2.2)
            }
        }

        var body: (root: V, chest: V, head: V, sway: Double, rise: Double) {
            let sway = sin(bar) * drive
            let rise = shot.move == .rise ? drive * (0.5 - 0.5 * cos(bar * 0.5)) : 0.0
            let root = V(42 * sway, 42 + beat * 25 - rise * 23, 0)
            let lean = shot.track?.target == .body ? V(80 * motion.x, 55 * motion.y, 0) : .zero
            let chest = root + V(-27 * sway, -215 - 10 * energy, 14) + lean
            let head = chest + V(-22 * sway, -110 + 11 * beat, 7)
            return (root, chest, head, sway, rise)
        }

        /// Move the wrist in the arm plane. Solve two joint angles instead
        /// of stretching the links. Keep the elbow clear of a folded singularity
        /// and the target on the performer's screen-right side.
        private func handPose(_ upper: Double, _ lower: Double, side: Double) -> (Double, Double) {
            guard side > 0, shot.track?.target == .hand, motion != .zero else { return (upper, lower) }
            let a = 137.0, b = 99.0
            let x = max(10, a * sin(upper) + b * sin(lower) + 120 * motion.x)
            let y = a * cos(upper) + b * cos(lower) + 120 * motion.y
            let r = min(a + b, max(85, hypot(x, y)))
            let cosBend = (r * r - a * a - b * b) / (2 * a * b)
            var bend = acos(min(1, max(-1, cosBend)))
            // The untracked step can extend slightly past straight. Ease out
            // of that branch near the origin to keep tiny motions continuous.
            let near = max(0, 1 - 20 * hypot(motion.x, motion.y))
            bend += 2 * min(0, lower - upper) * near
            let shoulder = atan2(x, y) - atan2(b * sin(bend), a + b * cos(bend))
            return (shoulder, shoulder + bend)
        }

        mutating func perform() {
            let (root, chest, head, sway, rise) = body
            let stride = shot.move == .step ? 1.0 : 0.0
            let sweep = shot.move == .conduct ? 1.0 : 0.0
            let turn = 0.38 * cos(bar) * drive
            scenery(head: head, root: root)

            // Fixed foot contacts. Equal-length thigh and shin meet at the forward
            // intersection of the two spheres around hip and ankle.
            let order = angle < 0 ? [-1.0, 1.0] : [1.0, -1.0]
            for side in order {
                let lift = max(0, cos(bar) * side) * stride * drive
                let hip = root + V(side * 46, 0, side * 12 * sway)
                let foot = V(side * (101 + 22 * lift), 401 - 89 * lift, 72 * lift)
                let axis = foot - hip
                let dist = max(0.001, sqrt(axis.x * axis.x + axis.y * axis.y + axis.z * axis.z))
                let normal = axis / dist
                let bend = sqrt(max(0, 206 * 206 - dist * dist / 4))
                let pole = V(side * 0.32, 0, 1)
                let orthogonal = pole - normal * (normal.z + side * 0.32 * normal.x)
                let length = sqrt(orthogonal.x * orthogonal.x + orthogonal.y * orthogonal.y + orthogonal.z * orthogonal.z)
                let knee = (hip + foot) * 0.5 + orthogonal * (bend / max(0.001, length))
                link(hip, knee, 41, 28)
                link(knee, foot, 32, 18, bright: true)
                joint(knee, 25)
                link(foot + V(0,-12,0), foot + V(side * 21,22,44), 21, 33)
            }
            link(root + V(0,-55,0), root + V(0,14,0), 57, 72)
            link(chest, root + V(0,-49,0), 88, 52)
            link(chest, head, 31, 25)
            for i in 0..<4 {
                let row = chest + V(0, 62 + Double(i) * 23, 37)
                let w = 67 - Double(i) * 6
                line([project(row + V(-w, 0, 0)), project(row + V(0, 22, 30)),
                      project(row + V(w, 0, 0))], i == 0 ? light : edge, 4.2)
            }
            for side in order {
                let collar = chest + V(side * 101, 2 + side * 11 * sway, side * turn * 104)
                link(chest + V(0,36,32), collar, 44, 35, bright: true)
                let wave = sin(bar + side * .pi / 2) * drive
                let upper = 0.29 + 0.16 * wave + 1.85 * rise + sweep * (0.73 + wave * 0.38)
                let lower = upper + 0.45 + 0.31 * wave + (0.52 * sweep) - 0.28 * stride
                let (shoulder, forearm) = handPose(upper, lower, side: side)
                let elbow = collar + V(side * sin(shoulder) * 137, cos(shoulder) * 137, -29)
                let wrist = elbow + V(side * sin(forearm) * 99, cos(forearm) * 99, 72)
                let palm = wrist + V(side * sin(forearm) * 32, cos(forearm) * 32, 12)
                link(collar, elbow, 31, 19)
                joint(collar, 32)
                link(elbow, wrist, 26, 13, bright: true)
                joint(elbow, 18)
                link(wrist, palm, 12, 17)
                for digit in -2...2 {
                    let a = forearm + Double(digit) * 0.20
                    let base = palm + V(side * cos(a) * Double(digit) * 6, -sin(a) * Double(digit) * 6, 0)
                    let end = base + V(side * sin(a), cos(a), 0.18) * (29 - Double(abs(digit)) * 5)
                    line([project(base),project(end)], black, 7)
                    line([project(base),project(end)], light, 3)
                }
            }
            let core = project(chest + V(0,19,68))
            oval(core, 30, 30, black)
            oval(core, 24 + 3 * energy, 24 + 3 * energy, light, 2.8)
            oval(core, 10 + 7 * energy, 10 + 7 * energy, accent)
            if performer == .stack {
                stackHelmet(head, tilt: turn)
            } else {
                helmet(head, tilt: turn)
            }
        }
    }
}
