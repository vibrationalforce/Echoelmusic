extension FieldShader {
    /// The looks' numbers, read by the shader at buffer 2 — mirrored by BYTE LAYOUT in the MSL
    /// `Look` struct (33 scalar `float` values): changed in both places in one commit. All zero draws the
    /// rings alone; the video layer binds the film's looks (`FieldExport.film`).
    @frozen public struct LookUniforms: Sendable {
        public static let wordCount = 33
        var primary: Float = 0
        var partner: Float = 0
        var blend: Float = 0
        var dishK: Float = 0
        var dishStrength: Float = 0
        var dishHex: Float = 0
        var moireK1: Float = 0
        var moireK2: Float = 0
        var moirePhase: Float = 0
        var rippleK: Float = 0
        var filmPhase: Float = 0
        var turns: Float = 0
        var auroraRays: Float = 0
        var fold: Float = 1
        /// 1 − the fold's fade light, so all-zero uniforms still draw at full light.
        var foldDark: Float = 0
        var band0: Float = 0
        var band1: Float = 0
        var band2: Float = 0
        var band3: Float = 0
        var band4: Float = 0
        var band5: Float = 0
        var band6: Float = 0
        var band7: Float = 0
        var band8: Float = 0
        var band9: Float = 0
        var band10: Float = 0
        var band11: Float = 0

        var red: Float = 0
        var green: Float = 0
        var blue: Float = 0
        var vein: Float = 0
        var phase: Float = 0
        var accent: Float = 0

        public init() {}

        /// One frame of `FieldLookMotion`.
        public init(_ shown: FieldLookMotion.Shown) {
            primary = Float(shown.primary.shaderIndex)
            partner = Float(shown.partner.shaderIndex)
            blend = Float(shown.mix)
            dishK = Float(shown.dishK)
            dishStrength = Float(shown.dishStrength)
            dishHex = Float(shown.dishHex)
            moireK1 = Float(shown.moireK1)
            moireK2 = Float(shown.moireK2)
            moirePhase = Float(shown.moirePhase)
            rippleK = Float(shown.rippleK)
            filmPhase = Float(shown.filmPhase)
            turns = Float(shown.turns)
            auroraRays = Float(shown.auroraRays)
            fold = Float(shown.fold)
            foldDark = Float(1 - shown.foldLight)
            // Colour Clouds is standalone, so it and the voxel look can share these twelve slots.
            let voxels = shown.primary == .voxel || (shown.isBlending && shown.partner == .voxel)
            let levels = voxels ? shown.voxel.levels : shown.clouds.weights
            if voxels {
                red = Float(shown.voxel.finish.x)
                green = Float(shown.voxel.finish.y)
                blue = Float(shown.voxel.finish.z)
                vein = Float(shown.voxel.finish.w)
                phase = Float(shown.voxel.phase)
                accent = Float(shown.voxel.accent)
            }
            band0 = levels[0]
            band1 = levels[1]
            band2 = levels[2]
            band3 = levels[3]
            band4 = levels[4]
            band5 = levels[5]
            band6 = levels[6]
            band7 = levels[7]
            band8 = levels[8]
            band9 = levels[9]
            band10 = levels[10]
            band11 = levels[11]
        }
    }
}
