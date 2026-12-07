import SwiftUI

/// 400 player designs (music players, video players and bookmarking, listening modes, browse/play/bookmarks), each drawn from a real iOS screen on Mobbin and
/// rebuilt from the shared layout, palette, type and control vocabulary.
enum MusicDesignCatalog {
    static let all: [MusicDesign] = build()

    private typealias P = MusicPalette

    // swiftlint:disable:next function_body_length
    private static func build() -> [MusicDesign] {
        var designs: [MusicDesign] = []
        func add(_ name: String, _ app: String, _ screen: String, _ layout: MusicLayout, _ palette: MusicPalette,
                 _ type: MusicType = .system, art: ArtShape = .rounded(16), bg: MusicBackground = .gradient,
                 scrub: ScrubberStyle = .line, transport: TransportStyle = .plain) {
            designs.append(MusicDesign(id: designs.count + 1, name: name, app: app, screen: screen, layout: layout,
                                       palette: palette, type: type, art: art, background: bg,
                                       scrubber: scrub, transport: transport))
        }

        // Classic now playing
        add("Cocoa Podcast", "Brink", "e39701ce-59d7-4e7d-890c-ff065f52f620", .classic, P.cocoa, .rounded, transport: .circle)
        add("Graphite Reader", "Matter", "645583e5-83eb-40b7-b14a-5cad4b6f27c0", .classic, P.graphite, art: .rounded(8), bg: .solid, scrub: .thick)
        add("Cherry Lesson", "Nibble", "c8b6c2bc-8f33-43da-8573-7083435115a4", .classic, P.cherry, art: .rounded(6), bg: .solid)
        add("Lake Quietness", "Calm Sleep", "c6d7b43a-d5b7-4d68-bb12-e2f202a80134", .classic, P.midnight, .rounded, art: .rounded(12), scrub: .hairline, transport: .circle)
        add("Warm Blur", "Apple News", "7a593acc-4089-4ad6-8897-c0386cf587f0", .classic, P.desert, art: .rounded(14), bg: .blurredArt, scrub: .thick)
        add("Porcelain", "ElevenLabs", "4fe972b4-d809-4122-a729-23e863296ffc", .classic, P.paper, .light, art: .rounded(24), bg: .solid, scrub: .hairline)
        add("Daily Brief", "Finimize", "0eac6a74-48ca-4a6a-bbb7-54b299e03e2a", .classic, P.blueprint, .mono, art: .rounded(18), bg: .solid, transport: .circle)

        // Full-bleed canvas
        add("Spotify Canvas", "Spotify", "c66551d2-de15-43e8-87e0-2c0131ba2e46", .canvas, P.spotify, bg: .video, transport: .circle)
        add("Radio Canvas", "Spotify", "9ac567d3-1921-4dd0-908e-d26af8b1f9cc", .canvas, P.spotify, .expanded, bg: .video, scrub: .thick, transport: .circle)
        add("Breathe Easy", "Breathwrk", "396a91fb-674f-4eda-8c18-fb8889715b9a", .canvas, P.forest, .rounded, bg: .video, scrub: .glass, transport: .glass)
        add("Restful Dunes", "Oura", "7be5795d-113c-493f-a297-ae5b4fbd4fc9", .canvas, P.desert, .serif, bg: .video, scrub: .hairline, transport: .circle)
        add("Crunchy Snow", "TIDE", "d72f9df6-5462-4b2b-ae04-bfc02020c90f", .canvas, P.mauve, .light, bg: .video, scrub: .hairline, transport: .glass)
        add("Song of the Week", "NYTimes", "179c094c-18cc-4d11-9589-b00dac869879", .canvas, P.midnight, .editorial, bg: .video)

        // Vinyl
        add("Pastel Record", "Liven", "8c33451b-40fe-4659-a955-57d375a7c195", .vinyl, P.pastel, .rounded, art: .circle, transport: .outline)
        add("Die On This Hill", "Bump", "7cea56c0-f8c5-42d1-a5df-678f678d5b7b", .vinyl, P.cream, art: .circle, bg: .blurredArt, transport: .glass)
        add("Sticker Spin", "Instagram", "3cfa2ec8-5d89-4a57-9548-01e45b72020b", .vinyl, P.midnight, art: .circle, bg: .solid, scrub: .waveform, transport: .circle)
        add("Lesson Vinyl", "Liven", "30e5b130-8b37-4613-876e-7ed177a608cd", .vinyl, P.paper, .rounded, art: .circle, bg: .solid, scrub: .dots, transport: .outline)
        add("Neon Record Club", "MD Vinyl", "94dc2b30-e4a7-455f-acf8-3411a45f1d2e", .vinyl, P.neon, .condensed, art: .circle, bg: .mesh, scrub: .segments, transport: .neon)

        // Turntable
        add("Splatter Vinyl", "MD Vinyl", "ed90f414-0b20-423c-b419-ddd7eeb5e883", .turntable, P.graphite, bg: .solid)
        add("Mixtapes", "Poolsuite FM", "aaffd71e-a7ce-4037-9ef5-c0479e6cc5c0", .turntable, P.mint, .mono, scrub: .dots)
        add("Midnight Platter", "MD Vinyl", "94dc2b30-e4a7-455f-acf8-3411a45f1d2e", .turntable, P.midnight, .serif, bg: .stars, scrub: .hairline)
        add("Duet Sunset", "Tinder", "fb243081-0a86-413a-9330-1aa362eac178", .turntable, P.sunset, .expanded, bg: .mesh, scrub: .thick)
        add("Acid Platter", "pliability", "dc109e25-697e-473b-adb4-52fa0771fb79", .turntable, P.acid, .mono, bg: .solid, scrub: .segments)

        // Click wheel
        add("Pod Classic", "Brink", "024da074-d0ed-470e-b30c-fbc0a49b4a46", .clickWheel, P.ipod)
        add("Pod Noir", "Brink", "024da074-d0ed-470e-b30c-fbc0a49b4a46", .clickWheel, P.podBlack, bg: .solid)
        add("Pod (Red)", "Brink", "024da074-d0ed-470e-b30c-fbc0a49b4a46", .clickWheel, P.podRed)
        add("Pod Mini Blue", "Brink", "024da074-d0ed-470e-b30c-fbc0a49b4a46", .clickWheel, P.podBlue, bg: .stars)
        add("Pod Nano Pink", "Brink", "024da074-d0ed-470e-b30c-fbc0a49b4a46", .clickWheel, P.podPink, bg: .mesh)

        // Retro hardware
        add("Poolsuite FM", "Poolsuite FM", "af59e33a-5baa-4331-8f77-94cad574a14a", .retroPanel, P.poolsuite, .mono, bg: .solid)
        add("Pool TV", "Poolsuite FM", "ba63a238-8c6e-4ec0-8a24-0ad76f4eb201", .retroPanel, P.cream, .mono, bg: .solid, scrub: .segments)
        add("Mint Mixtape", "Poolsuite FM", "aaffd71e-a7ce-4037-9ef5-c0479e6cc5c0", .retroPanel, P.mint, .mono, scrub: .dots)
        add("Living Room Hi-Fi", "Google TV", "7e69071f-532b-4ff6-b961-503e263865ba", .retroPanel, P.graphite, .condensed, bg: .solid, scrub: .thick)
        add("Tokyo Disco", "Poolsuite FM", "af59e33a-5baa-4331-8f77-94cad574a14a", .retroPanel, P.neon, .mono, bg: .mesh, scrub: .waveform)

        // Waveform
        add("Orange Waves", "ElevenLabs", "afe6f3d0-1e04-47f3-969b-bfda655f04d3", .waveform, P.soundcloud, art: .rounded(4), bg: .solid, transport: .circle)
        add("Song Versions", "ElevenLabs", "afe6f3d0-1e04-47f3-969b-bfda655f04d3", .waveform, P.paper, .light, art: .rounded(12), bg: .solid)
        add("Audio Memo", "Journal", "0697467a-257c-4439-a155-ef035b1d9e99", .waveform, P.cream, .rounded, art: .rounded(10))
        add("Transcript Blue", "Otter AI", "26c472e8-30e4-4b2f-a413-c5e19adfe550", .waveform, P.pastel, transport: .circle)
        add("Transition Editor", "Spotify", "49fb0195-8195-473c-a8fe-e508167b5012", .waveform, P.graphite, art: .rounded(6), bg: .solid, transport: .pill)
        add("Trim Glow", "Instagram", "3cfa2ec8-5d89-4a57-9548-01e45b72020b", .waveform, P.neon, .expanded, art: .circle, bg: .mesh, transport: .neon)

        // Big type
        add("Headline Episode", "Neuecast", "c1987944-c25e-4f79-ad38-2a2d44bdd7f9", .bigType, P.paper, bg: .solid, scrub: .hairline, transport: .circle)
        add("Memory Mix", "Apple Photos", "d6180b87-d373-482d-b227-099130ccf975", .bigType, P.midnight, .expanded, bg: .video, scrub: .thick, transport: .glass)
        add("Courtyard Afternoon", "Forest", "38f75810-de89-4a2f-b43e-16e479869506", .bigType, P.forest, .light, transport: .glass)
        add("Daily Calm", "Calm Sleep", "b4b50f2f-b32b-45a7-b6da-6ffb365070e4", .bigType, P.mauve, .serif, bg: .video, transport: .glass)
        add("Listening Party", "Weverse", "7e0d096d-2e32-4137-939e-c0bb561982bf", .bigType, P.weverse, .condensed, bg: .solid, scrub: .thick, transport: .circle)
        add("Presents", "Tubi", "3c3380cd-6f5b-4919-af5e-476e0b52d276", .bigType, P.tubi, .condensed, bg: .solid, scrub: .segments, transport: .circle)

        // Orb & rings
        add("Spirograph", "Moonly", "11291242-f955-4e61-9d65-e3263ff87781", .orb, P.moonly, .rounded, bg: .mesh, scrub: .glass)
        add("Soothe Yourself", "Noom", "5062aaba-7824-44a5-b568-8a2af6a85fc2", .orb, P.mint, .serif)
        add("Sun Salutation", "Mindvalley", "9ab36e2e-1a22-43a4-b8bf-6f341c736e35", .orb, P.midnight, bg: .solid, scrub: .hairline)
        add("My Dear Body", "Moonly", "a2630565-db77-4a6b-9669-d39b2fd2d1e0", .orb, P.hatch, .light, bg: .blurredArt, scrub: .glass)
        add("Pose Timer", "pliability", "dc109e25-697e-473b-adb4-52fa0771fb79", .orb, P.lime, bg: .solid, scrub: .thick)
        add("Gemstone Polisher", "Opal", "582af872-497e-42e6-ba87-9074cac81117", .orb, P.opal, .rounded, bg: .blurredArt, scrub: .glass)

        // Floating card
        add("Heartbeat", "TIDE", "a57930f9-f07d-4338-b526-b4e374f16ad1", .card, P.midnight, bg: .solid)
        add("Untitled Mix", "TIDE", "e58b5270-60c8-408f-b778-9840d7fe37d4", .card, P.forest, .light, scrub: .hairline)
        add("Mix Builder", "Opal", "1aa56e1e-a816-47c3-8d58-c9d6ea7c592a", .card, P.neon, .rounded, bg: .mesh, scrub: .thick)
        add("Evening Rave Cues", "Hatch Sleep", "d9038f3d-7ec2-4b78-9162-ecc4b5123848", .card, P.hatch, .rounded, bg: .stars)
        add("Cocoa Card", "Brink", "f0c53021-bd47-4fca-a03e-f6f300b3c04e", .card, P.cocoa, .serif, bg: .blurredArt, scrub: .dots)

        // Player + queue
        add("Similar Tracks", "Shazam", "f6ca184f-2def-40ce-bb2a-92f503ebc5dd", .splitQueue, P.shazam, art: .rounded(0), bg: .solid)
        add("Up Next", "Hulu", "3d7f29ec-07da-4edc-8174-4a5f21eb762b", .splitQueue, P.hulu, art: .rounded(0), bg: .solid)
        add("Your Queue", "NYTimes", "a0b38967-d01e-4151-a7b0-d5673a87b89d", .splitQueue, P.paper, .editorial, art: .rounded(4), bg: .solid, scrub: .hairline)
        add("Soundtrack Picker", "Polarsteps", "52c805f6-5ca2-4a3c-b792-9b8ece0332dc", .splitQueue, P.pastel, .rounded, art: .rounded(14), transport: .circle)
        add("Pop Playlist", "Spotify Kids", "5c33f798-68d7-4627-9544-4718a6feb0af", .splitQueue, P.kids, .rounded, art: .rounded(10), scrub: .thick)

        // Dot matrix
        add("Voice Dots", "Perplexity", "67d0b752-e616-4f67-bf9b-745a32bf6981", .dotMatrix, P.graphite, .light, art: .rounded(20), bg: .dotGrid)
        add("Playing Dots", "Perplexity", "198935b7-3834-4a4e-8c47-e75830b3d64e", .dotMatrix, P.midnight, art: .circle, bg: .dotGrid)
        add("Phosphor", "Netflix", "c0d1f7cc-3d4f-42ba-835b-72aee8679fa3", .dotMatrix, P.terminal, .mono, art: .square, bg: .dotGrid)
        add("LED Marquee", "Tubi", "94115e75-84c1-4182-b26c-29bf46044127", .dotMatrix, P.neon, .condensed, art: .rounded(8), bg: .dotGrid)
        add("Paper Dots", "ElevenReader", "a056a95b-9dba-46c1-bc17-35e379cdcb50", .dotMatrix, P.paper, .serif, art: .circle, bg: .dotGrid)

        // DJ deck
        add("Mix Deck", "Spotify", "49fb0195-8195-473c-a8fe-e508167b5012", .deck, P.spotify, bg: .solid)
        add("Neon Deck", "Instagram", "3cfa2ec8-5d89-4a57-9548-01e45b72020b", .deck, P.neon, .expanded, bg: .mesh)
        add("Acid Deck", "pliability", "dc109e25-697e-473b-adb4-52fa0771fb79", .deck, P.acid, .mono, bg: .solid)
        add("Ocean Deck", "Google Photos", "ae493851-7066-41aa-8ee1-a34d9f91b46b", .deck, P.ocean)
        add("Party Deck", "Weverse", "6c4752ae-f839-43a3-97e9-096e7dc10562", .deck, P.soundcloud, .condensed, bg: .solid)

        // Glass HUD
        add("TV Glass", "Apple TV", "9d1a7760-4198-4a64-a363-0aedf2145576", .glassHUD, P.midnight, bg: .video)
        add("Store Glass", "Apple Store", "ccb204fc-a636-4d88-9910-760f8a16bac1", .glassHUD, P.midnight, .rounded, bg: .video)
        add("Serif Glass", "Calm Sleep", "b4b50f2f-b32b-45a7-b6da-6ffb365070e4", .glassHUD, P.mauve, .serif, bg: .video)
        add("Geometry Glass", "Moonly", "7da9d94d-dc40-4f54-b78d-329263982cad", .glassHUD, P.moonly, .rounded, bg: .mesh)
        add("Spectrum Glass", "Opal", "9379bde9-7dc0-48a9-bbd8-e231fb722861", .glassHUD, P.opal, .expanded, bg: .blurredArt)

        // Lyrics scroll
        add("Lyrics", "Shazam", "69ac09ec-844d-4ac5-abf2-550959ed6ae7", .lyrics, P.midnight, bg: .blurredArt)
        add("Transcript", "Brink", "dc4bf431-8eb4-45c6-aa53-fe16e0a95733", .lyrics, P.cocoa, .serif, transport: .circle)
        add("Highlighted Reader", "ElevenReader", "5c627524-cd63-4845-885a-77c7dace046c", .lyrics, P.paper, bg: .solid, scrub: .hairline)
        add("Lyrics Card", "Spotify", "c66551d2-de15-43e8-87e0-2c0131ba2e46", .lyrics, P.ocean, .expanded, scrub: .thick, transport: .circle)
        add("Subtitle Mono", "HBO Max", "8f842a14-d9b0-4116-aa95-e9309fd6a74a", .lyrics, P.netflix, .mono, bg: .solid, scrub: .hairline)

        // Stacked list
        add("Kids Stack", "Spotify Kids", "75c223b5-6a94-4ea7-840d-b035147ef37d", .stackList, P.kids, .rounded)
        add("Soundtrack Stack", "Polarsteps", "52c805f6-5ca2-4a3c-b792-9b8ece0332dc", .stackList, P.pastel, .rounded, art: .circle, bg: .solid)
        add("Party Stack", "Weverse", "21b4353e-2ed4-42fa-b063-5470409f8371", .stackList, P.weverse, .condensed, bg: .solid, scrub: .thick)
        add("Cue Library", "Hatch Sleep", "a59a0aa5-5e53-4d1e-99c2-9f84fad7641c", .stackList, P.hatch, bg: .stars)
        add("Radio Chart", "Shazam", "042e66f6-6d9b-47d1-a461-b57bd1c6b592", .stackList, P.blueprint, .expanded, scrub: .segments)

        // Terminal
        add("Green Screen", "Netflix", "c0d1f7cc-3d4f-42ba-835b-72aee8679fa3", .terminal, P.terminal, .mono, bg: .solid)
        add("Amber CRT", "HBO Max", "8f842a14-d9b0-4116-aa95-e9309fd6a74a", .terminal, P.amber, .mono, bg: .solid)
        add("Acid Shell", "Perplexity", "67d0b752-e616-4f67-bf9b-745a32bf6981", .terminal, P.acid, .mono, bg: .dotGrid)
        add("Blueprint Shell", "Otter AI", "26c472e8-30e4-4b2f-a413-c5e19adfe550", .terminal, P.blueprint, .mono, bg: .dotGrid)

        // Island
        add("Workout Island", "Future Pro", "50d44c95-e4c8-4e4a-b65b-1df69344b1e4", .island, P.midnight, bg: .video, transport: .glass)
        add("Sunset Island", "Apple Fitness", "0c625a3f-37c1-4ed5-9727-4eafb9100926", .island, P.sunset, .expanded, bg: .mesh, transport: .circle)
        add("Paper Island", "Google Gemini", "e11f77fb-9b6a-45c3-94c4-a3b29e879fde", .island, P.paper, .rounded, bg: .solid, transport: .outline)

        // Bottom sheet
        add("Timer Sheet", "Mindvalley", "449adc2b-ca83-4f92-a451-b517f0c27a99", .sheet, P.midnight, art: .circle, bg: .blurredArt, transport: .circle)
        add("Duet Sheet", "Tinder", "fb243081-0a86-413a-9330-1aa362eac178", .sheet, P.blueprint, .rounded, art: .rounded(20), bg: .mesh, transport: .glass)
        add("Meditation Sheet", "Life Reset", "a358e391-9178-4928-aa62-2b05c20e0c19", .sheet, P.graphite, .serif, art: .rounded(12), bg: .blurredArt)
        add("Night Sheet", "Hatch Sleep", "a59a0aa5-5e53-4d1e-99c2-9f84fad7641c", .sheet, P.hatch, .rounded, art: .circle, bg: .stars, scrub: .glass, transport: .glass)

        // Side rail
        add("Stronger Arms", "Noom", "f7e5a094-2cdb-4a64-bea3-f5a35b175754", .sideRail, P.paper, art: .rounded(18), bg: .solid, transport: .outline)
        add("Fitness Rail", "Apple Fitness", "0c625a3f-37c1-4ed5-9727-4eafb9100926", .sideRail, P.midnight, .expanded, art: .rounded(24), bg: .blurredArt, transport: .glass)
        add("Tracker Rail", "Paramount+", "67809519-7da1-4da0-a933-dacfb329eb47", .sideRail, P.ocean, .condensed, art: .rounded(10), transport: .circle)

        // ——— Video players & bookmarking (101–200) ———

        // Streaming overlay
        add("Netflix Overlay", "Netflix", "2070ec46-5424-4a50-acf2-9f5f90d39b79", .streamOverlay, P.netflix, bg: .video, scrub: .thick)
        add("Traitors Night", "Peacock", "73a80a9e-9d7e-4c6e-a9a9-03029097918a", .streamOverlay, P.midnight, .condensed, bg: .video, scrub: .hairline)
        add("Disney+ Glow", "Disney+", "263db3b5-d176-4ab7-964f-648f495e90db", .streamOverlay, P.disney, bg: .video, transport: .glass)
        add("HBO Purple", "HBO Max", "966de6cb-8a84-4079-82e6-89d5b3a74666", .streamOverlay, P.hbo, .expanded, bg: .video, scrub: .line)
        add("Paramount Blue", "Paramount+", "67809519-7da1-4da0-a933-dacfb329eb47", .streamOverlay, P.paramount, bg: .video, scrub: .thick, transport: .glass)

        // Preview scrub
        add("Scrub Peek", "Netflix", "77b8aaf5-f553-402b-aa46-81af43d8c15e", .previewScrub, P.netflix, bg: .solid, transport: .circle)
        add("Stained Glass", "Disney+", "221a02a2-fa95-4575-b2f6-689dea83db09", .previewScrub, P.disney, bg: .blurredArt, transport: .glass)
        add("Roku Purple", "Roku", "4fb8382c-f6cb-4eff-82a0-3d11dda8c587", .previewScrub, P.roku, .rounded)
        add("Matchday Scrub", "Premier League", "162580a8-b0c7-4cb9-805e-50fdb7b0edfd", .previewScrub, P.premier, .condensed, bg: .mesh, transport: .circle)
        add("Couch Scrub", "Google TV", "49c20f2e-b42b-4bdf-b0b1-367383b30623", .previewScrub, P.googleTV, bg: .solid, transport: .outline)

        // Filmstrip
        add("Tubi Strip", "Tubi", "196b719f-f54e-49bb-b193-38d7dc6c4df4", .filmstrip, P.tubi, .condensed, scrub: .thick)
        add("Snap Trim", "Snapchat", "79e3e2b1-e49f-434e-9f6d-4a4ece5ded88", .filmstrip, P.snap, .rounded, bg: .solid, transport: .circle)
        add("Retro Clip", "Retro", "c93d32f0-a25e-4ccb-b638-3aac24023d9f", .filmstrip, P.cream, .serif, bg: .solid, scrub: .hairline)
        add("Speed Strip", "Shopee", "4926cf87-7988-4bb0-a235-64f95c5f8e4f", .filmstrip, P.shopee, bg: .solid, scrub: .dots)
        add("Trip Trim", "Polarsteps", "12c19481-4ca7-4f5a-9b65-ca4e2ca07069", .filmstrip, P.midnight, .rounded, bg: .solid, scrub: .segments)

        // Key moments
        add("Key Moments", "HBO Max", "dca086e5-0bea-4193-8819-e154c4e0050e", .keyMoments, P.hbo, .condensed, bg: .solid)
        add("Moments Panel", "HBO Max", "1f83e466-7e7f-42da-b0f5-af7659fc12d4", .keyMoments, P.midnight, bg: .solid, scrub: .hairline)
        add("Race Moments", "Formula 1", "cda0d827-6902-4240-8911-860bc38d1060", .keyMoments, P.f1, .expanded, bg: .solid, scrub: .thick)
        add("Championship", "HBO Max", "791ec2e8-d86e-474c-a17d-1c0893dc7cdc", .keyMoments, P.neon, .condensed, bg: .mesh, scrub: .segments)
        add("Live Sports Moments", "Tubi", "94115e75-84c1-4182-b26c-29bf46044127", .keyMoments, P.tubi, bg: .gradient)

        // Saved moments
        add("Moments You've Saved", "Netflix", "9f584850-9b91-44d2-b23f-11480de297db", .savedMoments, P.netflix, bg: .solid)
        add("Bookmarks Tab", "Finimize", "996f25e3-73d3-4b46-b947-786701eaf18a", .savedMoments, P.paper, .mono, bg: .solid, scrub: .hairline)
        add("Saved Blinks", "Blinkist", "7d3822a8-6e3c-4420-a3ae-d841377a8cb2", .savedMoments, P.blinkist, .rounded, bg: .solid)
        add("Saved Stories", "Apple News", "ea2e356b-ce85-4abe-8fcf-46301defe993", .savedMoments, P.cherry, bg: .solid, scrub: .thick)
        add("Saved Articles", "NYTimes", "fd3e75af-e088-4f3d-a0d6-bb988f0c89b6", .savedMoments, P.paper, .editorial, bg: .solid, scrub: .hairline)

        // Clip a moment
        add("Clip a Moment", "Netflix", "ab3d66cc-017a-4f8e-9476-779e7f21d7ad", .clipEditor, P.netflix, bg: .solid)
        add("Edit Clip", "Whatnot", "1df102cf-662f-4838-a1e6-d9f6846ac2b1", .clipEditor, P.whatnot, .rounded, bg: .solid)
        add("Trim Selection", "X", "97e10d80-c0fe-4c9f-8bb0-d251ac4596fd", .clipEditor, P.xBlue, bg: .solid)
        add("Choose Clip", "Posh", "8f6ae07a-f6ba-4ff9-85b8-5c45c4617d2e", .clipEditor, P.snap, .expanded, bg: .blurredArt)
        add("Extend Clip", "Grok", "ab597260-def2-4e9c-b369-21b78327c703", .clipEditor, P.graphite, .mono, bg: .solid)

        // Bookmark sheet
        add("Bookmark Sheet", "Brink", "d8a8b965-a9d6-4e5b-b324-e06b42ccdb94", .bookmarkSheet, P.cocoa, .rounded, transport: .circle)
        add("Graphite Bookmark", "Brink", "d8a8b965-a9d6-4e5b-b324-e06b42ccdb94", .bookmarkSheet, P.graphite, bg: .blurredArt, transport: .glass)
        add("Crop Points", "Strava", "19401523-b40f-4925-bd00-a2967ae7fad3", .bookmarkSheet, P.strava, .condensed, bg: .solid, transport: .circle)
        add("Edit Link", "Linktree", "fa198dde-6235-4b42-8d1e-3dffbe06c490", .bookmarkSheet, P.linktree, .rounded, bg: .solid, transport: .outline)
        add("Gift Clip", "Uber Eats", "b4c9ff3b-9abe-43af-8dec-4ff3355adf0a", .bookmarkSheet, P.uber, bg: .solid, transport: .circle)

        // Favourites journal
        add("Favourites", "TIDE", "6108d397-da1a-4e0e-8226-95743aebbabb", .favoritesJournal, P.paper, .serif, bg: .solid)
        add("Dusk Journal", "TIDE", "6108d397-da1a-4e0e-8226-95743aebbabb", .favoritesJournal, P.mauve, .serif, bg: .blurredArt, scrub: .hairline)
        add("Memo Journal", "Journal", "0697467a-257c-4439-a155-ef035b1d9e99", .favoritesJournal, P.cream, .rounded)
        add("By Day", "Rodeo", "f088cb66-bb36-4765-b977-21893ac56f31", .favoritesJournal, P.places, .expanded, bg: .solid, scrub: .thick)
        add("Fan Diary", "Weverse", "154967f0-87a8-4fa4-9bcd-24cb43b2477c", .favoritesJournal, P.weverseLight, .condensed, bg: .solid)

        // Pinboard
        add("Saved Pins", "Pinterest", "683154cb-d6b8-489b-8444-b07d6bcf2cd6", .pinboard, P.pinterest, .rounded, bg: .solid)
        add("Dark Board", "Grok", "07035c7b-56bd-4801-9dcf-b3a0083f16f4", .pinboard, P.midnight, bg: .solid)
        add("Link Board", "Linktree", "f48e9e92-002d-4278-af73-bc5d4c5ce38c", .pinboard, P.linktree, bg: .blurredArt)
        add("Neon Board", "Opal", "1aa56e1e-a816-47c3-8d58-c9d6ea7c592a", .pinboard, P.neon, .expanded, bg: .mesh, scrub: .thick)
        add("Night Board", "Hatch Sleep", "d9038f3d-7ec2-4b78-9162-ecc4b5123848", .pinboard, P.hatch, .rounded, bg: .stars)

        // Save cards
        add("My Saves", "Rodeo", "713b7876-4371-4e1a-b906-f8a9f0a27f44", .saveCards, P.cream, .expanded, bg: .solid)
        add("Wishlist Saves", "Klarna", "fde08e14-48e7-4d49-bc0b-d2437abf905f", .saveCards, P.klarna, .rounded, bg: .solid)
        add("Saved Places", "Places", "050c2717-d351-4a49-8db9-d631cb34d043", .saveCards, P.places, .serif, bg: .solid)
        add("Saved Spots", "Polarsteps", "71a3e19d-88a3-4f46-bb8a-ec527ff3c4a1", .saveCards, P.pastel, .rounded)
        add("Watchlist", "eBay", "988afbad-3f59-4cc4-9454-dfa8a246d63c", .saveCards, P.ebay, bg: .solid, scrub: .thick)

        // Highlight rows
        add("Best Of", "Apple TV", "c29fd823-a05a-4117-befd-a70d1f8e8cdd", .highlightRows, P.midnight, bg: .solid)
        add("Highlights", "Weverse", "154967f0-87a8-4fa4-9bcd-24cb43b2477c", .highlightRows, P.weverseLight, .condensed, bg: .solid)
        add("Share Highlights", "Google Photos", "542f1182-4907-4cb9-a03a-f7bf444a8e52", .highlightRows, P.graphite, .rounded, bg: .solid)
        add("Playlist Rows", "IMDb", "c06564a8-0c15-47fe-b715-bfdd285aef79", .highlightRows, P.imdb, .expanded, bg: .solid, scrub: .thick)
        add("Trail Highlights", "komoot", "1ff3ac2a-3a66-4a74-a999-56f4a379bb79", .highlightRows, P.komoot, .rounded, bg: .solid)

        // Shorts feed
        add("Video Feed", "LinkedIn", "c1b6603d-ef2a-4d80-91e0-cffa00dccc01", .shortsFeed, P.linkedin, bg: .solid)
        add("F1 Moments", "Formula 1", "cda0d827-6902-4240-8911-860bc38d1060", .shortsFeed, P.f1, .expanded, bg: .solid, scrub: .thick)
        add("Watch Tab", "NYTimes", "851b01ae-dfed-452a-8fa3-98902e6c0e0d", .shortsFeed, P.midnight, .editorial, bg: .solid, scrub: .hairline)
        add("Caption Reel", "Me+", "b1fe6829-92cc-4ddf-a9fd-b06b1649622f", .shortsFeed, P.sunset, .rounded, bg: .solid)
        add("Imagine Reel", "Grok", "de892257-ed40-480a-a306-bdafc9d796b9", .shortsFeed, P.neon, .condensed, bg: .solid, scrub: .segments)

        // Editor timeline
        add("Reel Editor", "Instagram", "6ce460c6-5aa8-4009-8f77-f968f4350732", .editorTimeline, P.neon, bg: .solid)
        add("Sticker Track", "Instagram", "a3da2835-8f76-4400-a6ec-d7fee23def6b", .editorTimeline, P.graphite, .rounded, bg: .solid)
        add("Transition Timeline", "Spotify", "49fb0195-8195-473c-a8fe-e508167b5012", .editorTimeline, P.spotify, bg: .solid)
        add("Extend Timeline", "Grok", "ab597260-def2-4e9c-b369-21b78327c703", .editorTimeline, P.midnight, .mono, bg: .solid)
        add("Paint Timeline", "X", "f1adee04-7fdf-4158-a5a9-7fe2c9190b18", .editorTimeline, P.xBlue, bg: .solid)

        // Chapter list
        add("Chapters", "YouTube", "93e5deab-49c7-4867-b51f-bc279c3baf66", .chapterList, P.youtube, bg: .solid)
        add("Playlist Chapters", "IMDb", "c06564a8-0c15-47fe-b715-bfdd285aef79", .chapterList, P.imdb, .condensed, bg: .solid)
        add("Episode Chapters", "Hulu", "3d7f29ec-07da-4edc-8174-4a5f21eb762b", .chapterList, P.hulu, bg: .solid)
        add("Podcast Chapters", "Brink", "ad73e5ee-ae29-4037-9ab2-555c712b8ec8", .chapterList, P.cocoa, .rounded)
        add("Summary Chapters", "Blinkist", "be6d5525-ee5e-42e6-ac9a-e680f5e2234e", .chapterList, P.blinkist, .rounded, bg: .solid)

        // Lesson tabs
        add("Lectures", "Udemy", "a352c540-e583-451e-a143-cf4ea3be1862", .lessonTabs, P.udemy, bg: .solid)
        add("Dark Lectures", "Udemy", "e654e3ae-741a-4b1c-bcd8-d38becd88241", .lessonTabs, P.midnight, bg: .solid, scrub: .thick)
        add("Class Moments", "MasterClass", "50aab4ee-5d81-4fcd-a567-b8eddcdc954e", .lessonTabs, P.netflix, .serif, bg: .solid, scrub: .hairline)
        add("Course Parts", "Liven", "ea028f4f-9e81-4d6d-b3e6-052d28a36b60", .lessonTabs, P.pastel, .rounded)
        add("Pose Lessons", "pliability", "dc109e25-697e-473b-adb4-52fa0771fb79", .lessonTabs, P.lime, bg: .solid, scrub: .thick)

        // Inline note
        add("Page Player", "Notion", "37701f1b-da51-438e-94c5-cfc76098250e", .inlineNote, P.paper, .serif, bg: .solid, scrub: .hairline)
        add("Shopping Clip", "Amazon Shopping", "22e60e9e-1783-4cc9-9e75-7bb07545b19f", .inlineNote, P.amazon, bg: .solid)
        add("Audio Overview", "Google Gemini", "e11f77fb-9b6a-45c3-94c4-a3b29e879fde", .inlineNote, P.pastel, .rounded)
        add("Saved Posts", "Substack", "ad52b2fa-3a9b-4a50-9313-65cab2e4b87e", .inlineNote, P.substack, .editorial, bg: .solid, scrub: .thick)
        add("Reader Notes", "ElevenReader", "b5563b2a-bcbe-43cf-ac1c-fcf90add847c", .inlineNote, P.cream, .rounded)

        // Live events
        add("Live Match", "HBO Max", "791ec2e8-d86e-474c-a17d-1c0893dc7cdc", .liveEvents, P.hbo, .condensed, bg: .solid)
        add("Live Channel", "Tubi", "94115e75-84c1-4182-b26c-29bf46044127", .liveEvents, P.tubi, .rounded)
        add("Grand Prix Live", "Formula 1", "cda0d827-6902-4240-8911-860bc38d1060", .liveEvents, P.f1, .expanded, bg: .solid, scrub: .segments)
        add("Listening Party Live", "Weverse", "6c4752ae-f839-43a3-97e9-096e7dc10562", .liveEvents, P.hulu, bg: .solid)
        add("Matchday Live", "Premier League", "162580a8-b0c7-4cb9-805e-50fdb7b0edfd", .liveEvents, P.premier, .condensed, bg: .mesh, scrub: .thick)

        // Annotations
        add("Comment Pins", "Fabric", "6c569e87-afa3-47f9-ab7e-50722e8fcb45", .annotations, P.fabric, bg: .solid)
        add("Dark Comments", "Fabric", "4be754a2-e4cb-4927-b04e-872b86a2bd07", .annotations, P.graphite, bg: .solid)
        add("Speaker Notes", "Otter AI", "26c472e8-30e4-4b2f-a413-c5e19adfe550", .annotations, P.pastel, .rounded)
        add("Transcript Notes", "Brink", "dc4bf431-8eb4-45c6-aa53-fe16e0a95733", .annotations, P.cocoa, .serif)
        add("Highlight Notes", "ElevenReader", "5c627524-cd63-4845-885a-77c7dace046c", .annotations, P.paper, bg: .solid)

        // Remote trackpad
        add("TV Remote", "Google TV", "7e69071f-532b-4ff6-b961-503e263865ba", .remotePad, P.googleTV, bg: .solid)
        add("Siri Remote", "Apple TV", "e819ed3b-d87c-458f-b62f-91170591651f", .remotePad, P.midnight, .rounded, bg: .solid)
        add("Roku Remote", "Roku", "200a878e-a7bc-484e-98ec-0818af8d4b19", .remotePad, P.roku, .rounded)
        add("Night Remote", "Hatch Sleep", "a59a0aa5-5e53-4d1e-99c2-9f84fad7641c", .remotePad, P.hatch, .rounded, bg: .stars)
        add("Glass Remote Pad", "Apple TV", "9d1a7760-4198-4a64-a363-0aedf2145576", .remotePad, P.graphite, bg: .blurredArt)

        // Photo viewer
        add("Photo Video", "Google Photos", "e998faab-d344-44a6-882b-f375890d05f1", .photoViewer, P.googlePhotos, bg: .solid)
        add("Night Photos", "Google Photos", "ae493851-7066-41aa-8ee1-a34d9f91b46b", .photoViewer, P.midnight, bg: .solid)
        add("Memories", "Apple Photos", "8d6aaa7e-646b-41fd-90fd-eb65d2664a67", .photoViewer, P.midnight, .expanded, bg: .blurredArt)
        add("Imagine Viewer", "Grok", "de892257-ed40-480a-a306-bdafc9d796b9", .photoViewer, P.neon, bg: .mesh)
        add("Clip Picker", "Posh", "d5b75304-d90f-479d-97d6-0a78b8581889", .photoViewer, P.paper, .rounded, bg: .solid)

        // ——— Listening modes & surfaces (201–300) ———

        // Lock screen
        add("Workout Activity", "Future Pro", "6053e355-c9b4-46be-b92e-c728d74a29f6", .lockScreen, P.graphite, bg: .blurredArt)
        add("Focus Activity", "Life Reset", "e1bc6f94-e16f-403a-a717-21fd7cfe7c13", .lockScreen, P.midnight, .light, bg: .video, scrub: .hairline)
        add("Zone Activity", "Oura", "1e3c0935-bc5d-447e-b230-e25ae8f3c398", .lockScreen, P.forest, .serif, bg: .gradient)
        add("Race Activity", "Box Box Club", "cdaf9f32-73f7-4eac-9ddd-0fbce53ce411", .lockScreen, P.f1, .expanded, bg: .mesh, scrub: .thick)
        add("Memo Activity", "Journal", "19223d1d-da28-4082-adb1-5771944b5d47", .lockScreen, P.pastel, .rounded, bg: .blurredArt, scrub: .waveform)

        // Home widgets
        add("Streak Widgets", "pushr", "bd1913f9-cb73-4126-9c41-fb92dfe61b97", .widgetStack, P.paper, .expanded, bg: .solid)
        add("Flow Widgets", "Wispr Flow", "ebc9b9f9-e039-4f90-a892-4fc115ebd800", .widgetStack, P.pastel, .rounded)
        add("Night Widgets", "Starbucks", "17ed493c-ff1a-4cf8-92cc-4339f98b3775", .widgetStack, P.forest, bg: .gradient)
        add("Tide Widgets", "Tide Guide", "2241f7fb-2219-432b-9625-3d4aa485a9aa", .widgetStack, P.ocean, .rounded, bg: .blurredArt, scrub: .waveform)
        add("Neon Widgets", "Granola", "31f7fe7c-6dba-4732-b02a-7ec9ed9aa195", .widgetStack, P.neon, .condensed, bg: .mesh, scrub: .thick)

        // Sleep timer
        add("Sleep Ruler", "Brink", "de0bc3ac-8c9e-4604-96d0-bf4d2a2fbe44", .sleepTimer, P.midnight, bg: .solid)
        add("Title Timer", "Blinkist", "e3328e46-be3d-41b2-8731-9fa04b4300bb", .sleepTimer, P.blinkist, .rounded, bg: .solid)
        add("Solfeggio Timer", "Mindvalley", "04b5d4cf-728b-4bb7-bf84-20411dca0bff", .sleepTimer, P.cocoa, art: .circle, bg: .blurredArt)
        add("Starry Timer", "Hatch Sleep", "a59a0aa5-5e53-4d1e-99c2-9f84fad7641c", .sleepTimer, P.hatch, .rounded, art: .circle, bg: .stars)
        add("Quiet Timer", "Opal", "d10f7ec7-3efa-4473-8e39-a69976cc8610", .sleepTimer, P.opal, .light, bg: .mesh)

        // Focus timer
        add("Pomodoro", "Life Reset", "a15a78ef-29e5-4468-9c51-a779802e42cb", .focusTimer, P.midnight, .expanded, bg: .video)
        add("Deep Work", "Structured", "f724a5db-76fd-4df5-92e6-88ab2a51ebb9", .focusTimer, P.cherry, .rounded, bg: .solid)
        add("Quiet Hours", "Opal", "d10f7ec7-3efa-4473-8e39-a69976cc8610", .focusTimer, P.sunset, .mono, bg: .video)
        add("Session Timer", "Jomo", "ac22e3c9-5974-4d31-b371-4da5b9da5848", .focusTimer, P.graphite, bg: .solid)
        add("Acid Focus", "pushr", "ece8cca0-43a7-4747-86fa-8e1253bcf704", .focusTimer, P.acid, .condensed, bg: .dotGrid)

        // Workout
        add("Run Tracker", "Strava", "f8af89b7-6c19-4afd-9a87-2f8c53fe02e4", .workoutStats, P.strava, .condensed, bg: .solid)
        add("Indoor Run", "Oura", "242a57a8-f0de-4669-a9a6-4d7d46e0582c", .workoutStats, P.graphite, .light, bg: .gradient)
        add("Set Counter", "pushr", "ece8cca0-43a7-4747-86fa-8e1253bcf704", .workoutStats, P.midnight, .expanded, bg: .solid)
        add("Elapsed", "Future Pro", "25d4df50-48e6-42ca-8bd3-3becebb545cb", .workoutStats, P.paper, .mono, bg: .solid)
        add("Zone Sprint", "Oura", "1e3c0935-bc5d-447e-b230-e25ae8f3c398", .workoutStats, P.lime, .condensed, bg: .solid)

        // Live chat
        add("Live Replay Chat", "Weverse", "61cc7383-3341-46df-a5d5-a8c991aecf56", .liveChat, P.youtube, bg: .solid)
        add("Auction Chat", "Whatnot", "96f375a4-ec2f-4063-b65b-aaf1a6031f4a", .liveChat, P.whatnot, .rounded, bg: .blurredArt)
        add("Live Session", "Substack", "9b2b7b68-c0e4-48bc-ab52-9f0eddfc73f2", .liveChat, P.substack, bg: .solid)
        add("Hangout", "Yubo", "f0359650-490f-4d97-9a9a-e209d89377ab", .liveChat, P.snap, .rounded, bg: .solid)
        add("Stream Room", "Telegram", "0fa1d707-e6f0-4192-bd61-fae7431d310c", .liveChat, P.hbo, bg: .gradient)

        // Reactions
        add("Reaction Bar", "IMDb", "3a741637-f875-4e59-98c3-c89351e0561b", .reactions, P.imdb, .rounded, art: .rounded(20), bg: .solid)
        add("Comment Hearts", "Spotify", "00020880-3e2f-4935-b5a4-defefc35990d", .reactions, P.spotify, art: .rounded(12), transport: .circle)
        add("Party Hearts", "Azar", "333c74de-8838-450f-bf03-0a6f748ddb4e", .reactions, P.neon, .condensed, art: .circle, bg: .mesh, transport: .neon)
        add("Friends Feed", "BFF", "3dad2c0a-fa1d-499a-a904-daff3d9fb019", .reactions, P.pastel, .rounded, art: .rounded(28))
        add("Viewer Hearts", "X", "27997c62-9163-40e9-8b30-a5f4abe3aff8", .reactions, P.xBlue, art: .circle, bg: .solid)

        // Soundscapes
        add("Soundscapes", "Oura", "7d22c95a-b604-4ec2-a298-acf0ecea75c2", .soundscapes, P.desert, bg: .blurredArt)
        add("Focus Soundscapes", "ElevenReader", "bf82bbb5-74e4-4ba1-9082-f8233e2e6bee", .soundscapes, P.paper, bg: .solid)
        add("Voice Picker", "Comet", "6fbdafc0-43ed-4272-bb35-d5f4962eeeeb", .soundscapes, P.cream, .rounded)
        add("Mood Tracks", "Google Photos", "a69096e8-c853-4308-ad8a-4896326f1b5d", .soundscapes, P.googlePhotos, bg: .solid)
        add("Night Soundscapes", "Me+", "fc95dd6b-6a3a-46e8-8723-f7afa9aead9f", .soundscapes, P.hatch, .rounded, bg: .stars)

        // Faders
        add("Mix Levels", "Opal", "16f4c0a8-16ff-4691-b516-a542630a8551", .faders, P.opal, .rounded, bg: .blurredArt)
        add("Studio Faders", "Spotify", "49fb0195-8195-473c-a8fe-e508167b5012", .faders, P.graphite, .mono, bg: .solid)
        add("Sunset Faders", "Tinder", "fb243081-0a86-413a-9330-1aa362eac178", .faders, P.sunset, .expanded, bg: .mesh)
        add("Amplify", "Meta AI", "ddae0831-2d11-442d-a33a-b543118d4edb", .faders, P.paper, bg: .solid)
        add("Neon Faders", "Opal", "16f4c0a8-16ff-4691-b516-a542630a8551", .faders, P.neon, .condensed, bg: .mesh)

        // Playback effects
        add("Playback Effects", "Brink", "04e29cbe-959f-4f11-9076-073ede0dfb76", .playbackEffects, P.graphite, .rounded, bg: .solid)
        add("Speed Menu", "Moonly", "7da9d94d-dc40-4f54-b78d-329263982cad", .playbackEffects, P.moonly, .rounded, bg: .mesh)
        add("Speaking Rate", "Pi", "23eb05d8-7ad6-4798-963c-96a2f0e426bd", .playbackEffects, P.cream, .serif, bg: .solid)
        add("Audio Cues", "Strava", "02a4b082-d68d-4ad8-8827-dc9810cbfbc7", .playbackEffects, P.strava, bg: .solid)
        add("Workout Audio", "Future Pro", "5a275b24-9713-4da1-b159-43ed540766b7", .playbackEffects, P.paper, bg: .solid)

        // Output picker
        add("AirPlay Picker", "Apple News", "ac092ec4-283f-4738-bd16-9529b4c3f86a", .outputPicker, P.desert, art: .rounded(16), bg: .blurredArt)
        add("TV AirPlay", "Moonly", "7da9d94d-dc40-4f54-b78d-329263982cad", .outputPicker, P.moonly, .rounded, art: .circle, bg: .mesh, transport: .glass)
        add("Speaker Room", "Google TV", "7e69071f-532b-4ff6-b961-503e263865ba", .outputPicker, P.googleTV, art: .rounded(24), bg: .solid, transport: .outline)
        add("Party Speakers", "Weverse", "6c4752ae-f839-43a3-97e9-096e7dc10562", .outputPicker, P.weverse, .condensed, art: .rounded(20), bg: .solid, transport: .circle)
        add("Mirror to TV", "Future Pro", "5a275b24-9713-4da1-b159-43ed540766b7", .outputPicker, P.paper, art: .rounded(28), bg: .solid, transport: .circle)

        // Stories
        add("Story Segments", "Brink", "7ebc7e57-894f-4e1f-ab7f-9b96aa191f5e", .stories, P.midnight, .rounded, bg: .solid)
        add("Real Moments", "BeReal.", "31a5d661-6301-42d9-97c3-d9302c819e71", .stories, P.midnight, .expanded, bg: .solid)
        add("Episode Story", "Tubi", "b127c4c5-ed0f-4354-b2cb-f16f2a544956", .stories, P.tubi, .condensed, bg: .solid)
        add("Quote Story", "Mindvalley", "21865e8c-9ed3-427b-b0f0-70a3b0d46916", .stories, P.hbo, .serif, bg: .solid)
        add("Glow Story", "Moonly", "b1b0df12-bc78-4048-af73-83999c7c5d5c", .stories, P.moonly, .rounded, bg: .solid)

        // Listening streak
        add("Listening Streak", "Brink", "25b055b2-386f-463e-943c-099849dd5f03", .streakCalendar, P.paper, bg: .solid)
        add("Day Streak", "Noom", "5c506133-1cc8-470f-b791-468980acda12", .streakCalendar, P.cream, .light)
        add("Weekly Streak", "Strava", "02f8ff4a-0d9d-492b-8be8-08fb9e9fe486", .streakCalendar, P.strava, .condensed, bg: .solid)
        add("Achievement Month", "Quizlet", "be32b9bb-fa60-457c-a1c0-aece62345c71", .streakCalendar, P.pastel, .rounded)
        add("Memories Calendar", "BeReal.", "73a3b56c-a8f6-423f-9351-f511fcdf9999", .streakCalendar, P.midnight, bg: .solid)

        // Listening stats
        add("Stats Rings", "Brink", "25b055b2-386f-463e-943c-099849dd5f03", .statsDashboard, P.paper, .rounded, bg: .solid)
        add("Progress Board", "Mindvalley", "cce2d6e8-e3ab-4ba5-bec6-ac64814b2243", .statsDashboard, P.pastel, .rounded)
        add("Win Stats", "LinkedIn", "ac97796a-bc39-417a-a3ec-b92d96040c1d", .statsDashboard, P.whatnot, .expanded, bg: .solid)
        add("Program Stats", "Life Reset", "fcf43f8f-c27b-46c1-bcaa-421eb516d8f2", .statsDashboard, P.graphite, .mono, bg: .solid)
        add("Consistency", "Future Pro", "3c231a93-01d5-4a75-9863-efcb0774fa30", .statsDashboard, P.mint, .serif)

        // Car mode
        add("Dashboard", "Google TV", "7e69071f-532b-4ff6-b961-503e263865ba", .carMode, P.midnight, .rounded, bg: .solid)
        add("Night Drive", "Lyft", "6d446952-0977-4b12-945d-4351d62a58ae", .carMode, P.neon, .expanded, bg: .solid)
        add("Road Trip", "Polarsteps", "12c19481-4ca7-4f5a-9b65-ca4e2ca07069", .carMode, P.sunset, .condensed, bg: .mesh)
        add("Delivery Mode", "Instacart", "3ef61bc6-79bd-4b40-b45a-76798e0b02e5", .carMode, P.cream, .rounded, bg: .solid)
        add("Pit Wall", "Formula 1", "cda0d827-6902-4240-8911-860bc38d1060", .carMode, P.f1, .condensed, bg: .solid)

        // Watch face
        add("Watch Classic", "Future Pro", "50d44c95-e4c8-4e4a-b65b-1df69344b1e4", .watchFace, P.graphite, bg: .solid)
        add("Watch Zone", "Oura", "1e3c0935-bc5d-447e-b230-e25ae8f3c398", .watchFace, P.lime, bg: .solid)
        add("Watch Sunset", "Strava", "1e98a45d-14c5-4ef1-bc13-a5d65b2e6320", .watchFace, P.sunset, .rounded, bg: .mesh)
        add("Watch Paper", "Jomo", "33f005dd-806b-467c-b7e0-563e8116e26a", .watchFace, P.paper, bg: .solid)
        add("Watch Neon", "Granola", "31f7fe7c-6dba-4732-b02a-7ec9ed9aa195", .watchFace, P.neon, bg: .stars)

        // Big numeral
        add("Countdown", "Messages", "f8d9681d-1640-4d56-b333-893c9cd440e5", .bigNumeral, P.midnight, .rounded, bg: .solid)
        add("Set One", "pushr", "ece8cca0-43a7-4747-86fa-8e1253bcf704", .bigNumeral, P.graphite, .expanded, bg: .solid)
        add("Streak Number", "Noom", "5c506133-1cc8-470f-b791-468980acda12", .bigNumeral, P.cream, .light, bg: .solid)
        add("Poster Number", "Weverse", "7e0d096d-2e32-4137-939e-c0bb561982bf", .bigNumeral, P.weverse, .condensed, bg: .solid)
        add("Neon Number", "Tubi", "3c3380cd-6f5b-4919-af5e-476e0b52d276", .bigNumeral, P.tubi, .condensed, bg: .mesh)

        // Breathing
        add("Breathing Bear", "Alan", "9e1cdf0f-c6c4-4456-9402-a706d762f3da", .breathing, P.forest, .rounded)
        add("Breath Minutes", "Breathwrk", "e8332082-dc15-4776-bf7d-0148eff323b4", .breathing, P.calmNavy, .rounded, bg: .blurredArt)
        add("Soothe Rings", "Noom", "5062aaba-7824-44a5-b568-8a2af6a85fc2", .breathing, P.mint, .serif)
        add("Solfeggio Breath", "Mindvalley", "04b5d4cf-728b-4bb7-bf84-20411dca0bff", .breathing, P.midnight, bg: .solid)
        add("Aura Breath", "Moonly", "11291242-f955-4e61-9d65-e3263ff87781", .breathing, P.moonly, .light, bg: .mesh)

        // Bedside
        add("Sleep Tracking", "Me+", "fc95dd6b-6a3a-46e8-8723-f7afa9aead9f", .bedside, P.hatch, bg: .stars)
        add("Hatch Bedside", "Hatch Sleep", "a59a0aa5-5e53-4d1e-99c2-9f84fad7641c", .bedside, P.calmNavy, .rounded, bg: .gradient)
        add("Amber Bedside", "Oura", "6bb84995-0c9e-4849-929b-a79d046b367c", .bedside, P.amber, .mono, bg: .solid)
        add("Dawn Bedside", "Calm Sleep", "c6d7b43a-d5b7-4d68-bb12-e2f202a80134", .bedside, P.sunset, .light, bg: .mesh)
        add("Session Bedside", "Oura", "6bb84995-0c9e-4849-929b-a79d046b367c", .bedside, P.midnight, .serif, bg: .solid)

        // Marquee
        add("Party Marquee", "Weverse", "7e0d096d-2e32-4137-939e-c0bb561982bf", .marquee, P.weverse, .condensed, art: .rounded(20), bg: .solid, transport: .circle)
        add("LED Board", "Tubi", "94115e75-84c1-4182-b26c-29bf46044127", .marquee, P.tubi, .mono, art: .rounded(8), bg: .dotGrid, scrub: .dotMatrix)
        add("Ticker", "Finimize", "0f68a750-8f04-4f12-8bdc-c7a5a7166cc7", .marquee, P.blueprint, .mono, art: .rounded(18), bg: .solid, scrub: .segments)
        add("Neon Sign", "Azar", "333c74de-8838-450f-bf03-0a6f748ddb4e", .marquee, P.neon, .expanded, art: .circle, bg: .mesh, transport: .neon)
        add("Acid Ticker", "SHEIN", "a2cccf86-2f7c-4a81-9433-c9f545ab615b", .marquee, P.acid, .condensed, art: .square, bg: .solid, scrub: .thick)

        // ——— Browse, play & bookmarks (301–400) ———

        // Streaming home
        add("Hulu Home", "Hulu", "f274634c-e6d6-4b8e-83db-b139cc6b6125", .streamHome, P.hulu, .expanded, bg: .solid)
        add("Tubi Home", "Tubi", "ed9063c9-e747-45cf-b9c6-f71bedefcd9e", .streamHome, P.tubi, .rounded)
        add("HBO Home", "HBO Max", "9268f63c-845b-4db1-96aa-6b71cbc4fe4e", .streamHome, P.hbo, bg: .solid)
        add("Peacock Home", "Peacock", "1fa8bcf7-b0c3-447f-9d6b-8c535e2d556a", .streamHome, P.midnight, .condensed, bg: .solid)
        add("Disney+ For You", "Disney+", "19bc083e-19c2-41a3-b2eb-19f571c5b0ae", .streamHome, P.disney, .rounded)

        // Top 10
        add("Top 10 Movies", "Hypelist", "62a3bd6d-05f8-4d8b-bfd9-c6d95290b2aa", .top10Rail, P.paper, .rounded, bg: .solid)
        add("Top 10 Series", "HBO Max", "9268f63c-845b-4db1-96aa-6b71cbc4fe4e", .top10Rail, P.midnight, .condensed, bg: .solid)
        add("Most Popular", "Tubi", "ed9063c9-e747-45cf-b9c6-f71bedefcd9e", .top10Rail, P.tubi, .condensed)
        add("Chart Toppers", "Shazam", "945f2386-ca33-47e6-89c4-10f8d80640b1", .top10Rail, P.blueprint, .expanded)
        add("Neon Top 10", "Netflix", "77b8aaf5-f553-402b-aa46-81af43d8c15e", .top10Rail, P.netflix, .condensed, bg: .mesh)

        // Picker grid
        add("Asset Picker", "LinkedIn", "ec23b45c-6410-44a8-b21a-84ab059b935d", .pickerGrid, P.graphite, bg: .solid)
        add("Highlight Picker", "Google Photos", "0d4bc4f7-778e-4265-8ef2-bec3dbae1c19", .pickerGrid, P.googlePhotos, bg: .solid)
        add("Camera Roll", "Halide Mark III", "ec26cbad-d613-4a27-a793-4f0e52b1b2aa", .pickerGrid, P.midnight, .mono, bg: .solid)
        add("Select Items", "Claude", "e4322240-f757-4fb1-8e14-be231be668b8", .pickerGrid, P.cream, .serif, bg: .solid)
        add("Media Grid", "Meta AI", "8b415248-a9a0-40bf-a564-b9f36295bec4", .pickerGrid, P.pastel, .rounded)

        // Collection
        add("Starred", "Brink", "5c37319b-b13f-460b-964f-260ca3027392", .collectionDetail, P.cream, .rounded)
        add("The Daily", "NYTimes", "0f11739c-34d7-4cfd-9664-f978e2df56ec", .collectionDetail, P.paper, .editorial, bg: .solid)
        add("Binaural Beats", "Liven", "b51acdb9-eb2f-421c-9229-bd3bc750f1d3", .collectionDetail, P.pastel, .rounded)
        add("Add to Collection", "ElevenReader", "65a917c0-9c65-4454-a73f-4ac9152b784e", .collectionDetail, P.graphite, bg: .solid)
        add("Reading Path", "Deepstash", "b69faa2d-ceee-4453-ac9b-13fcc026288f", .collectionDetail, P.cocoa, .serif)

        // Show page
        add("Series Page", "Tubi", "e3179f62-76c2-4dc7-b496-c5c81e5f5cc2", .showPage, P.tubi, .rounded)
        add("Episodes", "Hulu", "e0c660d4-912f-4626-b815-9494eef5dee1", .showPage, P.cocoa, bg: .solid)
        add("Season One", "Disney+", "62f41ffa-8e70-43c7-b2c3-1375cef11809", .showPage, P.disney, bg: .solid)
        add("Episode List", "HBO Max", "41b5458f-fca6-412d-9f50-1dd50ffffaf2", .showPage, P.midnight, bg: .solid)
        add("Traitors Page", "Peacock", "4fea9bd9-f9fa-4607-9292-fa347834a47f", .showPage, P.graphite, .condensed, bg: .solid)

        // Swipe deck
        add("Swipe to Play", "Tinder", "f8bd6e4f-d68c-4a73-9d18-1129f40c6890", .swipeDeck, P.midnight, .rounded, bg: .solid)
        add("Double Deck", "Tinder", "f2c3e612-7fc4-4771-9877-192e0c3578b3", .swipeDeck, P.neon, .rounded, bg: .mesh)
        add("Sunset Deck", "Tinder", "e2532228-cd02-4d77-9356-e4de2777302d", .swipeDeck, P.sunset, .expanded, bg: .mesh)
        add("Paper Deck", "Tinder", "c48c8b8b-6365-41b6-bc51-f9ddd35c12d7", .swipeDeck, P.paper, .rounded, bg: .solid)
        add("Neon Deck Swipe", "Tinder", "c16c95fe-0258-4751-a786-1c384b8fe042", .swipeDeck, P.hbo, .condensed, bg: .stars)

        // Moments map
        add("Pinned Mixes", "corner", "36eda124-f700-435a-82d4-1a23cfce0065", .momentsMap, P.cream, .expanded)
        add("World Places", "Places", "232011c5-0a17-44f6-8271-028db57e5b16", .momentsMap, P.places, .serif, bg: .solid)
        add("Trip Map", "Polarsteps", "3c03cf19-fbe2-44ee-8dd2-2b3b6cc732d9", .momentsMap, P.midnight, .rounded, bg: .solid)
        add("Photo Cluster Map", "Hypelist", "5c0fac3c-7dec-4d4c-b429-dd99d10c6738", .momentsMap, P.mint, .rounded)
        add("Post Map", "Grab", "4441e580-6bc8-4485-a39f-0305858e49ea", .momentsMap, P.forest, bg: .gradient)

        // Journey
        add("Journey", "Life Reset", "5399e436-0997-4c68-ba14-57f5fe8ef79e", .journeyTimeline, P.paper, .expanded, bg: .solid)
        add("State of Mind", "Journal", "4b5c4cd3-7a7e-4e31-a54d-456f3b009b37", .journeyTimeline, P.pastel, .rounded)
        add("Fabric Timeline", "Fabric", "813d0a7e-51b0-4fef-9928-555c8b75a882", .journeyTimeline, P.fabric, bg: .solid)
        add("Night Journey", "Oura", "6bb84995-0c9e-4849-929b-a79d046b367c", .journeyTimeline, P.midnight, .serif, bg: .solid)
        add("Trail Journey", "komoot", "1ff3ac2a-3a66-4a74-a999-56f4a379bb79", .journeyTimeline, P.komoot, .rounded, bg: .solid)

        // Search & browse
        add("Genre Search", "Tubi", "68dbbc3e-6a7a-4e6b-99a4-ab950761a54b", .searchBrowse, P.tubi, .rounded)
        add("Discover", "Shazam", "945f2386-ca33-47e6-89c4-10f8d80640b1", .searchBrowse, P.paper, bg: .solid)
        add("Search Library", "Matter", "76a0d190-0263-4fb9-bd4f-6be3423da975", .searchBrowse, P.graphite, bg: .solid)
        add("Top Results", "Hulu", "aac78001-ab81-49ed-ac1e-89fedfb63243", .searchBrowse, P.hulu, bg: .solid)
        add("Podcast Search", "Brink", "1288f4ad-7042-434b-857e-3ea480892958", .searchBrowse, P.cream, .rounded)

        // Recents
        add("Recent Sessions", "pliability", "b66105e5-f437-4331-8ace-bdc4a28d8c5c", .recentsList, P.lime, bg: .solid)
        add("Session History", "Oura", "6bb84995-0c9e-4849-929b-a79d046b367c", .recentsList, P.midnight, .serif, bg: .solid)
        add("Continue Program", "Mindvalley", "d0126524-ec6c-4b6f-9788-678073b37416", .recentsList, P.hbo, .condensed, bg: .solid)
        add("Continue Listening", "ElevenReader", "c827984d-8097-4629-82e3-a81954f6ab71", .recentsList, P.paper, .rounded, bg: .solid)
        add("My Learning", "Udemy", "46bbf396-16fc-4c2a-8145-86cd9fa4c065", .recentsList, P.udemy, .serif, bg: .solid)

        // Cover flow
        add("Cover Flow", "Brink", "024da074-d0ed-470e-b30c-fbc0a49b4a46", .posterShelf, P.graphite, bg: .gradient)
        add("Binaural Flow", "Liven", "b51acdb9-eb2f-421c-9229-bd3bc750f1d3", .posterShelf, P.pastel, .rounded, transport: .circle)
        add("Poster Flow", "Hypelist", "62a3bd6d-05f8-4d8b-bfd9-c6d95290b2aa", .posterShelf, P.midnight, .condensed, bg: .stars, transport: .glass)
        add("Neon Flow", "Opal", "1aa56e1e-a816-47c3-8d58-c9d6ea7c592a", .posterShelf, P.neon, .expanded, bg: .mesh, transport: .neon)
        add("Warm Flow", "Apple Store", "96c19716-e26f-4f8f-8c12-a86e9c7937f6", .posterShelf, P.desert, .rounded, bg: .blurredArt, transport: .circle)

        // Split pane
        add("Player + List", "Hulu", "3d7f29ec-07da-4edc-8174-4a5f21eb762b", .splitPane, P.hulu, bg: .solid)
        add("Now + Queue", "Shazam", "f6ca184f-2def-40ce-bb2a-92f503ebc5dd", .splitPane, P.shazam, bg: .solid)
        add("Watch + Playlist", "IMDb", "c06564a8-0c15-47fe-b715-bfdd285aef79", .splitPane, P.imdb, .expanded, bg: .solid)
        add("Lecture Split", "Udemy", "a352c540-e583-451e-a143-cf4ea3be1862", .splitPane, P.udemy, bg: .solid)
        add("Episode Split", "Disney+", "62f41ffa-8e70-43c7-b2c3-1375cef11809", .splitPane, P.disney, .rounded)

        // Hearts inbox
        add("Highlights", "Matter", "76a0d190-0263-4fb9-bd4f-6be3423da975", .heartsInbox, P.graphite, .serif, bg: .solid)
        add("Artifacts", "Perplexity", "1ee399ea-3d02-443b-b558-507f63e683a7", .heartsInbox, P.cream, bg: .solid)
        add("My Extracts", "Blinkist", "85db391b-27a2-468e-a1d1-b50a93fbd457", .heartsInbox, P.blinkist, .rounded, bg: .solid)
        add("Saved Library", "ChatGPT", "ddce8e34-6e6d-432e-a64d-d72ecb9b8626", .heartsInbox, P.paper, bg: .solid)
        add("Amber Highlights", "Matter", "76a0d190-0263-4fb9-bd4f-6be3423da975", .heartsInbox, P.amber, .mono, bg: .solid)

        // Folders
        add("Boards", "Freeform", "ec7654f2-413c-4ee5-a18f-753ab762b9cd", .foldersBoard, P.paper, .rounded, bg: .solid)
        add("Playlists For You", "Brink", "442d1c66-914c-4e8b-b0fa-eb9d6620a5c6", .foldersBoard, P.pastel, .rounded)
        add("Magazines", "Apple News", "56ea2411-8849-4f59-b9fc-e53ecd7b704b", .foldersBoard, P.cherry, .serif, bg: .solid)
        add("Spaces", "Fabric", "4417cfa4-28b4-4db7-8ba7-3170b2e9cfb5", .foldersBoard, P.fabric, bg: .solid)
        add("Night Folders", "Hatch Sleep", "d9038f3d-7ec2-4b78-9162-ecc4b5123848", .foldersBoard, P.hatch, .rounded, bg: .stars)

        // Bento
        add("Bento Home", "Box Box Club", "39c95b5d-c600-4f07-812b-4d81cc347d91", .bentoDashboard, P.midnight, .expanded, bg: .solid)
        add("Recent Items", "Fabric", "4417cfa4-28b4-4db7-8ba7-3170b2e9cfb5", .bentoDashboard, P.fabric, .rounded, bg: .solid)
        add("For You Bento", "Deepstash", "87f171a2-a626-46c5-8136-967f6f303ceb", .bentoDashboard, P.cream, .serif)
        add("Memories Bento", "Bond", "1e24c65e-edee-4512-8623-ecbb73686c12", .bentoDashboard, P.paper, bg: .solid)
        add("Neon Bento", "Box Box Club", "39c95b5d-c600-4f07-812b-4d81cc347d91", .bentoDashboard, P.neon, .condensed, bg: .mesh)

        // Spotlight
        add("Spotlight", "Peacock", "1fa8bcf7-b0c3-447f-9d6b-8c535e2d556a", .spotlightHero, P.midnight, .serif, bg: .solid)
        add("What to Watch", "NYTimes", "06bb6210-84ab-4329-bae7-f3ca62d79f07", .spotlightHero, P.paper, .editorial, bg: .solid)
        add("Learn Something", "Apple Store", "96c19716-e26f-4f8f-8c12-a86e9c7937f6", .spotlightHero, P.pastel, .rounded)
        add("Nightmare Upstairs", "Hulu", "f274634c-e6d6-4b8e-83db-b139cc6b6125", .spotlightHero, P.hulu, .condensed, bg: .solid)
        add("Manifest Summit", "Mindvalley", "d0126524-ec6c-4b6f-9788-678073b37416", .spotlightHero, P.hbo, .expanded, bg: .mesh)

        // Passport
        add("All-Time Passport", "Flighty", "5ae29fe8-e962-43a0-a716-79153607252e", .passport, P.paper, bg: .solid)
        add("Night Passport", "Flighty", "5ae29fe8-e962-43a0-a716-79153607252e", .passport, P.calmNavy, bg: .stars)
        add("Blueprint Passport", "Flighty", "5ae29fe8-e962-43a0-a716-79153607252e", .passport, P.blueprint, .mono)
        add("Travel Passport", "Polarsteps", "3c03cf19-fbe2-44ee-8dd2-2b3b6cc732d9", .passport, P.pastel, .rounded)
        add("Race Passport", "Formula 1", "cda0d827-6902-4240-8911-860bc38d1060", .passport, P.f1, .expanded, bg: .solid)

        // Up next
        add("Continue Listening Card", "Brink", "442d1c66-914c-4e8b-b0fa-eb9d6620a5c6", .queueSheet, P.cocoa, .rounded)
        add("Reading Queue", "Deepstash", "b69faa2d-ceee-4453-ac9b-13fcc026288f", .queueSheet, P.cream, .serif)
        add("Your Queue Next", "NYTimes", "a0b38967-d01e-4151-a7b0-d5673a87b89d", .queueSheet, P.paper, .editorial, bg: .solid)
        add("Up Next Dark", "Hulu", "3d7f29ec-07da-4edc-8174-4a5f21eb762b", .queueSheet, P.hulu, bg: .solid)
        add("Episode Queue", "Weverse", "154967f0-87a8-4fa4-9bcd-24cb43b2477c", .queueSheet, P.weverseLight, .condensed, bg: .solid)

        // Film roll
        add("Choose Video", "Posh", "d5b75304-d90f-479d-97d6-0a78b8581889", .filmRollPicker, P.midnight, bg: .solid)
        add("Trim Roll", "Polarsteps", "12c19481-4ca7-4f5a-9b65-ca4e2ca07069", .filmRollPicker, P.graphite, .rounded, bg: .solid)
        add("Clip Roll", "Whatnot", "1df102cf-662f-4838-a1e6-d9f6846ac2b1", .filmRollPicker, P.whatnot, .rounded, bg: .solid)
        add("Snap Roll", "Snapchat", "79e3e2b1-e49f-434e-9f6d-4a4ece5ded88", .filmRollPicker, P.snap, bg: .solid)
        add("Paper Roll", "Retro", "c93d32f0-a25e-4ccb-b638-3aac24023d9f", .filmRollPicker, P.cream, .serif, bg: .solid)

        // Channel guide
        add("Live TV Guide", "Tubi", "ed9063c9-e747-45cf-b9c6-f71bedefcd9e", .channelGuide, P.tubi, .rounded)
        add("TV Guide", "Google TV", "7e69071f-532b-4ff6-b961-503e263865ba", .channelGuide, P.googleTV, bg: .solid)
        add("Channel Grid", "Roku", "200a878e-a7bc-484e-98ec-0818af8d4b19", .channelGuide, P.roku, bg: .solid)
        add("Sports Guide", "Peacock", "73a80a9e-9d7e-4c6e-a9a9-03029097918a", .channelGuide, P.midnight, .condensed, bg: .solid)
        add("Paper Guide", "Apple TV", "e819ed3b-d87c-458f-b62f-91170591651f", .channelGuide, P.paper, bg: .solid)

        return designs
    }

    /// Families in menu order, each with its designs.
    static var families: [(family: String, designs: [MusicDesign])] {
        var seen: [MusicLayout] = []
        for design in all where !seen.contains(design.layout) { seen.append(design.layout) }
        return seen.map { layout in (layout.family, all.filter { $0.layout == layout }) }
    }

    static func design(_ id: Int) -> MusicDesign {
        all.first { $0.id == id } ?? all[0]
    }
}
