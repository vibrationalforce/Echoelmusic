import XCTest
@testable import EchoelDSP

/// Every number here comes from the C++ original (Deepmaster `Engine.h` with its headers, 8×
/// oversampling, 48 kHz), built with `-ffp-contract=off`: nine settings, one fixed stereo program
/// of 24 000 samples (a 52 Hz kick every 0.25 s, two sines a side, noise from a fixed generator),
/// every 997th output sample and the energy of the whole output. The Swift port takes the same
/// steps in the same order, so it agrees to the rounding of the platform's sin, cos, tanh and exp.
final class DeepmasterTests: XCTestCase {
    private struct Reference {
        let name: String
        let settings: Deepmaster.Settings
        let samples: [(Int, Double, Double)]
        let energy: Double
    }

    /// The program the reference was rendered from.
    private static func program(_ n: Int, _ seed: inout UInt32) -> (Double, Double) {
        let t = Double(n) / 48_000
        let kickTime = Double(n % 12_000) / 48_000
        let kick = Foundation.exp(-kickTime * 22) * Foundation.sin(2 * Double.pi * 52 * kickTime) * 0.7
        seed = seed &* 1_103_515_245 &+ 12_345
        let noise = Double((seed >> 9) & 0xffff) / 32_768 - 1
        let left = kick + 0.25 * Foundation.sin(2 * Double.pi * 220 * t)
            + 0.12 * Foundation.sin(2 * Double.pi * 3150 * t) + 0.05 * noise
        let right = kick * 0.9 + 0.22 * Foundation.sin(2 * Double.pi * 330 * t + 0.4)
            + 0.1 * Foundation.sin(2 * Double.pi * 7400 * t) - 0.04 * noise
        return (left, right)
    }

    private func render(_ settings: Deepmaster.Settings, count: Int = 24_000) -> [(Double, Double)] {
        let master = Deepmaster(sampleRate: 48_000, settings: settings)
        var seed: UInt32 = 12_345
        var out: [(Double, Double)] = []
        out.reserveCapacity(count)
        for n in 0..<count {
            let x = Self.program(n, &seed)
            out.append(master.tick(x.0, x.1))
        }
        return out
    }

    private static var references: [Reference] {
        var list: [Reference] = []
        do {
            var s = Deepmaster.Settings()
            let samples: [(Int, Double, Double)] = [
                (0, 0, 0),
                (997, -0.011266553092575064, 0.18943014106645714),
                (1994, -0.39817919840986921, -0.67944780705244823),
                (2991, -0.45563617308539256, -0.48895938901288022),
                (3988, 0.0014177062073084748, -0.20639985807708591),
                (4985, -0.17915715438608446, -0.017940247631791514),
                (5982, 0.045224637246926332, 0.15932596834607868),
                (6979, 0.031647045450439878, 0.31401244561352176),
                (7976, -0.027974053378394953, 0.093878671144919199),
                (8973, 0.12897208698056714, -0.22782338718157183),
                (9970, -0.14058875387503919, -0.14684455270508168),
                (10967, 0.15083313238214244, -0.069581109863929874),
                (11964, -0.071631612053914925, -0.057732912518129939),
                (12961, 0.18338451674318501, 0.24263549112901275),
                (13958, -0.49747040627118361, -0.19180329983927855),
                (14955, -0.35845198391607447, -0.32462576211520633),
                (15952, -0.12630734370198071, -0.38263578518190988),
                (16949, -0.16922856446955237, -0.20762887746471867),
                (17946, 0.11852331832433562, -0.066252821667333039),
                (18943, -0.07740607668615393, -0.0073674717158568491),
                (19940, 0.07455186596757353, 0.28395825893687821),
                (20937, -0.061052485304586387, 0.30561962627477279),
                (21934, -0.022732437611927739, -0.039369547754292258),
                (22931, 0.074650978506515003, -0.22785977255531925),
                (23928, -0.11568613065962823, -0.10465879893651496),
            ]
            list.append(Reference(name: "defaults", settings: s, samples: samples, energy: 2400.0150614074087))
        }
        do {
            var s = Deepmaster.Settings()
            s.console = 1; s.consoleDrive = 6; s.even = 30; s.odd = 20; s.crosstalk = -40
            s.punch = 3; s.mud = -2; s.presence = 2; s.air = 3; s.tilt = 1
            s.highPassSlope = 1; s.highPass = 30; s.monoBelow = 120
            let samples: [(Int, Double, Double)] = [
                (0, 0, 0),
                (997, -0.12476355825118875, 0.13867881420507644),
                (1994, 0.0089724058614609453, -0.075896745417795258),
                (2991, 0.094669994208029948, -0.070688578425982695),
                (3988, 0.064001295096395058, 0.25739052358843578),
                (4985, 0.43308708082402958, -0.12703213998516216),
                (5982, -0.071406561660270401, 0.22002541188803731),
                (6979, 0.36858026628545199, 0.32756586615323485),
                (7976, -0.24417896124581889, 0.3091786502883781),
                (8973, -0.077895771934373179, -0.043456698733683741),
                (9970, -0.10640651263942785, -0.26422574905856472),
                (10967, -0.18095937322921785, 0.036158101199681887),
                (11964, 0.40422470782347353, -0.58449951620150364),
                (12961, 0.03753497741318159, 0.22490552859533205),
                (13958, 0.18178360522464315, 0.062226432136463013),
                (14955, -0.13547289155020323, 0.17233317845190274),
                (15952, 0.059281486032196025, 0.13706109641834074),
                (16949, 0.12953693596509758, -0.014097966587244428),
                (17946, -0.02718066193887261, 0.14555726141802405),
                (18943, 0.4061941365821129, -0.40286110062328229),
                (19940, -0.16755978770354701, 0.37307530176234044),
                (20937, 0.21203172820880573, 0.33086544503581644),
                (21934, -0.31491202774566701, 0.13740355184807018),
                (22931, -0.039171546860982856, -0.10634790364015322),
                (23928, -0.093121696745928184, -0.17448318662115592),
            ]
            list.append(Reference(name: "console, tone EQ, high-pass and mono below", settings: s, samples: samples, energy: 3565.6103310162935))
        }
        do {
            var s = Deepmaster.Settings()
            s.glueThreshold = -18; s.glueRatio = 4; s.glueMix = 100; s.glueAttack = 10; s.glueRelease = 150
            s.glueAutoRelease = true; s.glueMakeup = 3; s.glueFeedback = true; s.console = 2; s.consoleDrive = 3
            let samples: [(Int, Double, Double)] = [
                (0, 0, 0),
                (997, -0.029286669453338326, 0.096311879467617822),
                (1994, -0.42266338319796409, -0.54504929279025127),
                (2991, -0.27787460889028281, -0.32121318329070486),
                (3988, 0.011186970171225016, -0.1314252140959189),
                (4985, -0.10759814713494387, -0.010167933501446577),
                (5982, 0.049354743655941266, 0.13368035129824193),
                (6979, 0.030256503343946282, 0.25027190212803513),
                (7976, -0.031630204061261227, 0.076125382189237784),
                (8973, 0.10287797512617593, -0.18894718549911216),
                (9970, -0.11081156199236904, -0.1101665695134761),
                (10967, 0.12232681044492863, -0.050257468195823912),
                (11964, -0.037242833507666433, -0.058887650129188562),
                (12961, 0.12087904212710669, 0.12630402317146852),
                (13958, -0.36609679326043609, -0.21960881475182376),
                (14955, -0.22784507690054642, -0.21106682506939126),
                (15952, -0.084798864066947394, -0.25727838317262691),
                (16949, -0.10378008024629072, -0.13550089246415162),
                (17946, 0.10331982897831073, -0.041117068762379069),
                (18943, -0.038653772858081942, -0.012966657579993355),
                (19940, 0.078898354583804273, 0.2276403652946053),
                (20937, -0.045434325700031725, 0.2322127383507665),
                (21934, -0.027582580106620794, -0.030230596280660285),
                (22931, 0.053208336976109494, -0.18215796685258906),
                (23928, -0.095436644081172389, -0.071929608900574524),
            ]
            list.append(Reference(name: "feedback glue with auto release", settings: s, samples: samples, energy: 1325.1499372920118))
        }
        do {
            var s = Deepmaster.Settings()
            s.muMix = 100; s.muDrive = 6; s.muThreshold = -20; s.muTime = 4; s.muMidSide = true
            s.lowBoost = 4; s.lowAttenuation = 2; s.highBoost = 3; s.highAttenuation = 2; s.console = 3
            let samples: [(Int, Double, Double)] = [
                (0, 0, 0),
                (997, -0.011642358448497857, 0.034022668818814515),
                (1994, -0.12834872338272293, -0.19100401142196127),
                (2991, -0.10938860667962634, -0.12133762283813417),
                (3988, -0.0079664209956466954, -0.049181144354455857),
                (4985, -0.031862629698376228, -0.015137942728453934),
                (5982, 0.0039416092436693247, 0.034086459406791544),
                (6979, 0.017622644761036352, 0.085948128632569967),
                (7976, -0.013281756889924376, 0.03028905119600437),
                (8973, 0.038641463992688793, -0.06399648732460507),
                (9970, -0.032296304607163005, -0.033496845145817404),
                (10967, 0.034269784392521214, -0.01241252871239115),
                (11964, -0.0048793195275043423, -0.029174969664799971),
                (12961, 0.034720488405957942, 0.048475984338917602),
                (13958, -0.12676823778233171, -0.064923861590588758),
                (14955, -0.091158400996452865, -0.084498274652554328),
                (15952, -0.03199280050933092, -0.099169890201304234),
                (16949, -0.041612469456005309, -0.044425650512550721),
                (17946, 0.022962102333883874, -0.014356484895315574),
                (18943, -0.0074078977003193677, -0.014606737432622755),
                (19940, 0.011893593149797974, 0.073886690675036393),
                (20937, -0.0038037031847545687, 0.083068163698396952),
                (21934, -0.016826114378255912, -0.0070740510839900081),
                (22931, 0.025065959162158445, -0.06277145591775278),
                (23928, -0.030131691163134119, -0.018296356431125933),
            ]
            list.append(Reference(name: "mid/side vari-mu with passive EQ", settings: s, samples: samples, energy: 149.00544350887759))
        }
        do {
            var s = Deepmaster.Settings()
            s.tapeMix = 100; s.tapeDrive = 9; s.tapeSpeed = 0; s.tapeBias = 2; s.tapeBump = 2; s.tapeMemory = 60
            s.eqDomain = 1; s.highPassSlope = 2
            let samples: [(Int, Double, Double)] = [
                (0, 0, 0),
                (997, -0.071042942665633074, 0.013336642613926725),
                (1994, 0.24077339527250549, 0.059081374633958683),
                (2991, 0.25036049398061611, 0.15241465578460284),
                (3988, 0.28463903035548471, 0.062456580166370401),
                (4985, 0.061589610163845648, 0.076198037514180236),
                (5982, -0.012875241131433721, 0.14009385944178201),
                (6979, 0.090780719514332933, 0.24340791038154766),
                (7976, -0.14772492779387419, 0.090944971915587647),
                (8973, 0.1357812054499708, -0.18309873985336339),
                (9970, -0.15408538354355439, -0.1570233847025366),
                (10967, 0.081533429280837538, -0.11408512439972406),
                (11964, -0.025748945466116231, -0.10622720750526082),
                (12961, 0.068313567996297092, 0.093026008787512479),
                (13958, 0.17332531910412316, 0.25674738844664519),
                (14955, 0.20068529691364412, 0.28781930359040808),
                (15952, 0.29556330716048279, 0.052002347373060323),
                (16949, 0.031812079897121065, -0.022120330623429382),
                (17946, 0.13677288019482203, -0.052375744225075516),
                (18943, -0.037435987353060918, -0.054888676525856488),
                (19940, -0.025127806356735578, 0.20463207873492253),
                (20937, 0.011017778800391561, 0.23346087719391909),
                (21934, -0.13662392125223052, -0.0028930933178908757),
                (22931, 0.12484987645063332, -0.17369559836526349),
                (23928, -0.13984635358183461, -0.11959598113905742),
            ]
            list.append(Reference(name: "tape at 15 ips on the mid channel", settings: s, samples: samples, energy: 1532.8122483687225))
        }
        do {
            var s = Deepmaster.Settings()
            s.sub = .init(shape: 0, drive: 6, mix: 80, threshold: -6)
            s.bass = .init(shape: 1, drive: 6, mix: 80, threshold: -6)
            s.lowMids = .init(shape: 2, drive: 6, mix: 80, threshold: -6)
            s.body = .init(shape: 3, drive: 6, mix: 80, threshold: -6)
            s.presenceBand = .init(shape: 4, drive: 6, mix: 80, threshold: -6)
            s.airBand = .init(shape: 0, drive: 6, mix: 80, threshold: -6)
            s.bandAutoGain = true; s.push = 6
            let samples: [(Int, Double, Double)] = [
                (0, 0, 0),
                (997, -0.019757333667462181, 0.35459748997786761),
                (1994, -0.40155871624755402, -0.72478279384550992),
                (2991, -0.46471572168259512, -0.52701825084178022),
                (3988, -0.05510020565254297, -0.23499055603949459),
                (4985, -0.18526303291619955, -0.015407936839879505),
                (5982, 0.050844917837830288, 0.19957980400626318),
                (6979, 0.055163495947580701, 0.44643476666756393),
                (7976, -0.036830478871134616, 0.15606224751366993),
                (8973, 0.18116633905230742, -0.35825703250517016),
                (9970, -0.16132135405786224, -0.18525560039784927),
                (10967, 0.17274298591178958, -0.099305602192140227),
                (11964, -0.053611155318179463, -0.10539270315612861),
                (12961, 0.27318950708101392, 0.35112904364105335),
                (13958, -0.51559168114952869, -0.19316093119967087),
                (14955, -0.40967133876006423, -0.38140129344651946),
                (15952, -0.17832523582706736, -0.47113705054904992),
                (16949, -0.16922431037513597, -0.23114221063134771),
                (17946, 0.10719401842712729, -0.080971911912281772),
                (18943, -0.042996654600445591, -0.015223081285029919),
                (19940, 0.084136639798072177, 0.40898549912681137),
                (20937, -0.094820419274385601, 0.47928478208127223),
                (21934, -0.036103526849904394, -0.068280553496556026),
                (22931, 0.108172616483344, -0.35999533038439258),
                (23928, -0.13635152556239999, -0.12261238587475964),
            ]
            list.append(Reference(name: "six clipping bands with drive compensation", settings: s, samples: samples, energy: 3888.6755144358217))
        }
        do {
            var s = Deepmaster.Settings()
            s.vinyl = true; s.discSideHighPass = 120; s.discTrim = -4; s.discHighLimit = 5
            let samples: [(Int, Double, Double)] = [
                (0, 0, 0),
                (997, 0.44429101499839685, 0.51971145125319484),
                (1994, 0.085111561977664466, 0.13874817848416368),
                (2991, -0.10067451311315034, -0.088578652315881898),
                (3988, 0.080123580797362454, -0.14417567580085908),
                (4985, -0.20657077977586477, -0.113291848981),
                (5982, 0.19464855108576565, -0.042572156429008363),
                (6979, -0.16538061160634235, 0.022832846568691771),
                (7976, 0.10832906573125725, 0.20832451587926556),
                (8973, -0.066151486966750453, -0.014299356426340087),
                (9970, -0.070293861476166647, -0.11646486381143933),
                (10967, 0.14183407542936602, -0.098162811967733674),
                (11964, -0.19582178981269949, -0.034495770129329167),
                (12961, 0.57172058962941386, 0.36775760531784935),
                (13958, -0.033364257657632103, 0.28670044039722148),
                (14955, 0.16673893531245268, 0.24826480579099441),
                (15952, -0.066959924059952824, -0.096134530389694745),
                (16949, -0.1217655723381203, -0.13157110109536996),
                (17946, 0.11386955571002635, -0.13450854420983685),
                (18943, -0.21039853859796087, -0.0755871597426927),
                (19940, 0.21144371399848955, 0.0074356461006898642),
                (20937, -0.17238321840871124, 0.11633100584299423),
                (21934, 0.11303397549867557, 0.19312089298246127),
                (22931, -0.065965389660030682, -0.10042173750745848),
                (23928, -0.046985241902147361, -0.090826737055248921),
            ]
            list.append(Reference(name: "vinyl premaster", settings: s, samples: samples, energy: 971.24796941265595))
        }
        do {
            var s = Deepmaster.Settings()
            s.bass.mix = 50; s.bass.solo = true; s.eqDomain = 2; s.presence = 4
            let samples: [(Int, Double, Double)] = [
                (0, 0, 0),
                (997, 0.012506942473789003, 0.031572923215269756),
                (1994, -0.15835644061863732, -0.15804253993313275),
                (2991, -0.12105032493694053, -0.096088541858911539),
                (3988, -0.019361764939621381, -0.038162056835708232),
                (4985, -0.020308377494073455, -0.0016661065923519367),
                (5982, 0.024129172830548672, 0.014661003902202019),
                (6979, 0.012681881166582323, 0.016901618101509336),
                (7976, 0.0061314932338174142, 0.011508481031527715),
                (8973, 0.022104790903410002, 0.0025988538754515692),
                (9970, -0.016951142880780781, 7.3869464770946088e-05),
                (10967, 0.020670059219705002, -0.0017097690560129173),
                (11964, -0.019095259771695638, 0.00083064822987380697),
                (12961, 0.059419619488263298, 0.049693612768428042),
                (13958, -0.17136289767280344, -0.15017064474110578),
                (14955, -0.11924778113744963, -0.10269527525405675),
                (15952, -0.040818886260821127, -0.052797110940663569),
                (16949, -0.032974403579891946, -0.015893065701072032),
                (17946, 0.027810283028911604, 0.0021895278475419144),
                (18943, -0.0070707388843090514, 0.01314061009509675),
                (19940, 0.024364509407485462, 0.014388462230025979),
                (20937, 0.0014884441969601142, 0.0097827574608716772),
                (21934, 0.0014143148638887501, 0.0034498481300483932),
                (22931, 0.011316962049827633, -0.0012435376342721292),
                (23928, -0.017119086567308726, -0.0038213627054925784),
            ]
            list.append(Reference(name: "bass band soloed, EQ on the side", settings: s, samples: samples, energy: 116.58772734671773))
        }
        do {
            var s = Deepmaster.Settings()
            s.match = true; s.limiterStyle = 2; s.lookahead = 1; s.limiterRelease = 50; s.output = -3
            s.input = 6; s.ceiling = -1
            let samples: [(Int, Double, Double)] = [
                (0, 0, 0),
                (997, -0.01570511855630418, 0.26405794204121319),
                (1994, -0.28181820767453658, -0.48089092538720285),
                (2991, -0.38626130704309636, -0.41451075188296799),
                (3988, 0.0014304232152250937, -0.20825129148322044),
                (4985, -0.20472054197540984, -0.020500086814210141),
                (5982, 0.057128838500464268, 0.20126435652934985),
                (6979, 0.042719536907504088, 0.42387736578358376),
                (7976, -0.038661039364521727, 0.12974333578229494),
                (8973, 0.18187970160152919, -0.32128230727023277),
                (9970, -0.19925668153483991, -0.20812303592755999),
                (10967, 0.2068134892917895, -0.095405511325482681),
                (11964, -0.099333602348571692, -0.080059878733546849),
                (12961, 0.22704334568863815, 0.30040035367676232),
                (13958, -0.35221717649521483, -0.13579987042446237),
                (14955, -0.30354594228750076, -0.27490106701700701),
                (15952, -0.11869749844989057, -0.35958250081155696),
                (16949, -0.19092181290860694, -0.23424462544035013),
                (17946, 0.14785622800271531, -0.082649494166125811),
                (18943, -0.10361317807676192, -0.009861850535196108),
                (19940, 0.10106913333413349, 0.38495904511064249),
                (20937, -0.084046219386061799, 0.42072282610564404),
                (21934, -0.030778417495571458, -0.053304110983132896),
                (22931, 0.10203878666522627, -0.31145652992955408),
                (23928, -0.15794311959881652, -0.14288780429496409),
            ]
            list.append(Reference(name: "match, aggressive limiter, short lookahead", settings: s, samples: samples, energy: 2857.1295346465636))
        }
        return list
    }

    func testTheLatencyIsTheLimitersWindowPlusTheOversamplingFilters() {
        XCTAssertEqual(Deepmaster(sampleRate: 48_000).latency, 690)
    }

    /// The nine renders share nothing — each has a master of its own and starts the program from
    /// its own seed — so they run side by side (`sideBySide`), each in full, and are compared one
    /// after another as before.
    func testNineSettingsMatchTheOriginalSampleForSample() {
        let references = Self.references
        let settings = references.map(\.settings)
        // The renders only read the test case: `render` and its fixed program.
        let test = Apart(value: self)
        let outs = sideBySide(settings.count) { index in test.value.render(settings[index]) }
        XCTAssertEqual(outs.count, references.count, "every setting rendered")
        for (reference, out) in zip(references, outs) {
            for (n, left, right) in reference.samples {
                XCTAssertEqual(out[n].0, left, accuracy: 1e-9, "\(reference.name), left \(n)")
                XCTAssertEqual(out[n].1, right, accuracy: 1e-9, "\(reference.name), right \(n)")
            }
            let energy = out.reduce(0.0) { $0 + $1.0 * $1.0 + $1.1 * $1.1 }
            XCTAssertEqual(energy, reference.energy, accuracy: reference.energy * 1e-9, reference.name)
        }
    }

    func testAtTheDefaultsAQuietSineKeepsItsLevel() {
        let master = Deepmaster(sampleRate: 48_000)
        var peak = 0.0
        for n in 0..<24_000 {
            let x = 0.25 * Foundation.sin(2 * Double.pi * 1000 * Double(n) / 48_000)
            let y = master.tick(x, x)
            if n >= 12_000 { peak = Swift.max(peak, Swift.abs(y.0)) }
        }
        XCTAssertEqual(20 * Foundation.log10(peak / 0.25), 0, accuracy: 0.05)
        XCTAssertEqual(master.reduction, 0, accuracy: 1e-9)
    }

    func testAHotProgramStaysUnderTheTruePeakCeiling() {
        var s = Deepmaster.Settings()
        s.input = 12
        s.ceiling = -1
        let out = render(s, count: 12_000)
        // The sample peak; the peaks between samples are `TruePeakLimiterTests`' to measure.
        let ceiling = Foundation.exp(-1 * 0.11512925464970229)
        let peak = out.reduce(0.0) { Swift.max($0, Swift.abs($1.0), Swift.abs($1.1)) }
        XCTAssertLessThanOrEqual(peak, ceiling)
        XCTAssertGreaterThan(peak, ceiling * 0.8, "the limiter works, not the input trim alone")
    }

    func testNonFiniteInputEntersAsSilenceAndTheChainStaysFinite() {
        let master = Deepmaster(sampleRate: 48_000)
        var left: [Float] = [.nan, .infinity, -.infinity, 0.5]
        var right: [Float] = [0.5, .nan, 0.5, .nan]
        left.withUnsafeMutableBufferPointer { l in
            right.withUnsafeMutableBufferPointer { r in
                if let lb = l.baseAddress, let rb = r.baseAddress { master.process(left: lb, right: rb, frames: 4) }
            }
        }
        var seed: UInt32 = 1
        for n in 0..<4000 {
            let x = Self.program(n, &seed)
            let y = master.tick(x.0, x.1)
            XCTAssertTrue(y.0.isFinite && y.1.isFinite, "sample \(n)")
        }
    }

    func testSettingsAreClampedAndNonFiniteValuesTakeTheDefault() {
        var wild = Deepmaster.Settings()
        wild.input = 99
        wild.ceiling = .nan
        wild.console = 9
        wild.muTime = -2
        wild.bass.drive = .infinity
        wild.bass.shape = 7
        wild.lookahead = 0
        let master = Deepmaster(sampleRate: 48_000, settings: wild)
        XCTAssertEqual(master.settings.input, 24)
        XCTAssertEqual(master.settings.ceiling, -0.5)
        XCTAssertEqual(master.settings.console, 3)
        XCTAssertEqual(master.settings.muTime, 0)
        XCTAssertEqual(master.settings.bass.drive, 0)
        XCTAssertEqual(master.settings.bass.shape, 4)
        XCTAssertEqual(master.settings.lookahead, 0.5)
        master.settings.output = -40
        XCTAssertEqual(master.settings.output, -24)
    }

    func testAClampedSettingReachesTheSound() {
        // Assigning a property inside its own didSet does not call the observer again, so the
        // clamped settings must still configure the chain: an out-of-range or non-finite field
        // renders like the clamped value, and the other fields of the same assignment count.
        var wild = Deepmaster.Settings()
        wild.input = 30
        wild.output = -40
        wild.tilt = .nan
        var held = Deepmaster.Settings()
        held.input = 24
        held.output = -24
        let master = Deepmaster(sampleRate: 48_000)
        master.settings = wild
        XCTAssertEqual(master.settings, held)
        var seed: UInt32 = 12_345
        let expected = render(held, count: 6_000)
        for n in 0..<6_000 {
            let x = Self.program(n, &seed)
            let y = master.tick(x.0, x.1)
            XCTAssertEqual(y.0, expected[n].0, accuracy: 1e-12, "left \(n)")
            XCTAssertEqual(y.1, expected[n].1, accuracy: 1e-12, "right \(n)")
            if Swift.abs(y.0 - expected[n].0) > 1e-12 { break }
        }
    }

    func testResetRendersTheSameAsAFreshChain() {
        var s = Deepmaster.Settings()
        s.glueMix = 100
        s.glueThreshold = -20
        s.tapeMix = 50
        let first = render(s, count: 3000)
        let master = Deepmaster(sampleRate: 48_000, settings: s)
        var seed: UInt32 = 99
        for n in 0..<5000 {
            let x = Self.program(n, &seed)
            _ = master.tick(x.0, x.1)
        }
        master.reset()
        seed = 12_345
        for n in 0..<3000 {
            let x = Self.program(n, &seed)
            let y = master.tick(x.0, x.1)
            XCTAssertEqual(y.0, first[n].0, accuracy: 1e-12, "left \(n)")
            XCTAssertEqual(y.1, first[n].1, accuracy: 1e-12, "right \(n)")
        }
    }

    func testSwitchingToVinylCrossfadesInsteadOfJumping() {
        let master = Deepmaster(sampleRate: 48_000)
        var seed: UInt32 = 12_345
        var previous = (0.0, 0.0)
        var largest = 0.0
        for n in 0..<6000 {
            if n == 3000 { master.settings.vinyl = true }
            let x = Self.program(n, &seed)
            let y = master.tick(x.0, x.1)
            if n > 2990 && n < 3300 { largest = Swift.max(largest, Swift.abs(y.0 - previous.0)) }
            previous = y
        }
        XCTAssertLessThan(largest, 0.2, "no step larger than the program's own sample-to-sample change")
    }
}
