import Foundation

@main
struct VerifySpotify {
    @MainActor static func main() throws {
        if CommandLine.arguments.contains("--player-document") {
            print(SpotifyEmbeddedPlayer.document(session: "fixture")); return
        }
        var checks = 0
        func check(_ value: Bool, _ label: String) {
            precondition(value, label); checks += 1
        }
        func rejected(_ url: String, state: String = "expected") -> Bool {
            do { _ = try SpotifyService.authorizationCode(callback: URL(string: url)!, expectedState: state); return false }
            catch { return true }
        }
        let valid = URL(string: "cue-spotify://callback?code=authorized&state=expected")!
        check(try SpotifyService.authorizationCode(callback: valid, expectedState: "expected") == "authorized", "valid PKCE callback")
        check(rejected("cue-spotify://callback?code=stolen&state=wrong"), "reject wrong state")
        check(rejected("cue-spotify://callback?code=stolen"), "reject missing state")
        check(rejected("cue://callback?code=stolen&state=expected"), "dedicated scheme")
        check(rejected("cue-spotify://other?code=stolen&state=expected"), "reject wrong host")
        check(rejected("cue-spotify://callback/other?code=stolen&state=expected"), "reject wrong path")
        check(rejected("cue-spotify://callback?state=expected&error=access_denied"), "denied access")
        check(rejected("cue-spotify://callback?state=expected&code="), "reject empty code")
        let decoder = JSONDecoder()
        let track = #"{"id":"one","uri":"spotify:track:one","name":"Song","artists":[{"name":"Artist"}],"album":{"name":"Album","images":[]},"external_urls":{"spotify":"https://open.spotify.com/track/one"}}"#
        let modern = "{\"items\":[{\"item\":\(track)},{\"item\":null},{\"item\":{\"type\":\"episode\"}}],\"next\":\"https://api.spotify.com/v1/playlists/one/items?offset=50\"}"
        let page = try decoder.decode(SpotifyPage<SpotifyPlaylistEntry>.self, from: Data(modern.utf8))
        check(page.items.compactMap(\.item).count == 1, "modern items and unavailable/episode tolerance")
        check(page.next?.host == "api.spotify.com", "pagination decoded")
        let legacy = "{\"track\":\(track)}"
        let entry = try decoder.decode(SpotifyPlaylistEntry.self, from: Data(legacy.utf8))
        check(entry.item?.name == "Song", "legacy track compatibility")
        let searchPage = "{\"items\":[\(track)],\"next\":null}"
        let search = try decoder.decode(SpotifyPage<SpotifyTrack>.self, from: Data(searchPage.utf8))
        check(search.items.first?.subtitle == "Artist", "search continuation is a page")
        let token = try decoder.decode(SpotifyTokenResponse.self, from: Data(#"{"access_token":"fixture","expires_in":3600}"#.utf8))
        check(token.refresh_token == nil, "refresh need not rotate token")
        let old = try decoder.decode(SpotifyCredentials.self, from: Data(#"{"clientID":"public","accessToken":"fixture","refreshToken":"fixture","expiresAt":0}"#.utf8))
        check(!old.permitsInAppPlayback, "old Keychain grant remains readable and requires streaming authorization")
        var granted = old
        granted.scopes = "user-read-private streaming playlist-read-private user-read-email"
        check(granted.permitsInAppPlayback, "complete unordered streaming grant")
        granted.scopes = "streaming user-read-private"
        check(!granted.permitsInAppPlayback, "partial streaming grant is not enough")
        let sdk = "{\"paused\":false,\"position\":1200,\"duration\":180000,\"track_window\":{\"current_track\":\(track),\"next_tracks\":[\(track)]}}"
        let state = try decoder.decode(SpotifyLocalPlaybackState.self, from: Data(sdk.utf8))
        check(!state.paused && state.position == 1200 && state.duration == 180000, "SDK local transport times stay in milliseconds")
        check(state.track_window.next_tracks.first?.uri == "spotify:track:one", "SDK local queue decoded")
        let service = SpotifyService()
        service.cancelSignIn()
        check(!service.isAuthenticating && !service.isBusy, "canceling an idle sign-in does not block the next attempt")
        print("Spotify: \(checks) callback, authorization and API/SDK decoding checks passed. No account or live media used.")
    }
}
