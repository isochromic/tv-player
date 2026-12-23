import XCTest
@testable import OrkaCore

final class JellyfinTests: XCTestCase {

    private let server = "http://10.0.0.5:8096"

    private func playlist() -> Playlist {
        Playlist(id: "jf1", name: "Home", server: server, username: "alex", password: "",
                 jellyfin: JellyfinLogin(userId: "u1", token: "tok", serverName: "Home"))
    }

    func testAddressesToTry() {
        XCTAssertEqual(JellyfinClient.candidateAddresses("192.168.0.20"),
                       ["http://192.168.0.20:8096", "http://192.168.0.20", "https://192.168.0.20"])
        XCTAssertEqual(JellyfinClient.candidateAddresses("192.168.0.20:8920"),
                       ["http://192.168.0.20:8920", "https://192.168.0.20:8920"])
        XCTAssertEqual(JellyfinClient.candidateAddresses("media.example.com"),
                       ["https://media.example.com", "http://media.example.com", "http://media.example.com:8096"])
        XCTAssertEqual(JellyfinClient.candidateAddresses(" https://jf.example.com/web/index.html#!/home "),
                       ["https://jf.example.com"])
        XCTAssertEqual(JellyfinClient.candidateAddresses("http://nas.local:8096/"), ["http://nas.local:8096"])
        XCTAssertEqual(JellyfinClient.candidateAddresses(""), [])
    }

    func testPlaylistKinds() {
        let p = playlist()
        XCTAssertTrue(p.isJellyfin)
        XCTAssertFalse(p.isXtream)
        XCTAssertFalse(p.isM3U)
        XCTAssertFalse(p.hasLiveTV)
        // Old saves (no jellyfin field) still decode, as Xtream.
        let old = #"{"id":"a","name":"A","server":"http://x","username":"u","password":"p"}"#
        let decoded = try? JSONDecoder().decode(Playlist.self, from: Data(old.utf8))
        XCTAssertEqual(decoded?.isXtream, true)
        // Round trip keeps the login.
        let data = try! JSONEncoder().encode(p)
        XCTAssertEqual(try? JSONDecoder().decode(Playlist.self, from: data), p)
        // A Jellyfin server and an Xtream login on the same address aren't the same source.
        var x = p
        x.jellyfin = nil
        XCTAssertFalse(CloudMerge.sameSource(p, x))
    }

    func testSignInResponse() {
        let json = #"{"User":{"Name":"alex","Id":"abc123"},"AccessToken":"t0k","ServerId":"srv"}"#
        let info = JellyfinServerInfo(address: server, name: "Home", id: nil, version: "10.10.3")
        let login = JellyfinClient.parseAuth(Data(json.utf8), server: info)
        XCTAssertEqual(login, JellyfinLogin(userId: "abc123", token: "t0k", serverName: "Home", serverId: "srv"))
        XCTAssertNil(JellyfinClient.parseAuth(Data("{}".utf8), server: info))
        let pub = #"{"LocalAddress":"http://10.0.0.5:8096","ServerName":"Den","Version":"10.10.3","Id":"srv"}"#
        XCTAssertEqual(JellyfinClient.parseServerInfo(Data(pub.utf8), address: server)?.name, "Den")
        XCTAssertNil(JellyfinClient.parseServerInfo(Data("<html></html>".utf8), address: server))
    }

    func testAuthorizationHeader() {
        let c = JellyfinClient(device: JellyfinDevice(name: "Alex's \"iPhone\"", id: "dev1", version: "1.0"))
        XCTAssertEqual(c.authorization(token: "t"),
                       #"MediaBrowser Client="Kroma", Device="Alex's iPhone", DeviceId="dev1", Version="1.0", Token="t""#)
    }

    func testItemsMapOntoVodTypes() {
        let json = #"""
        {"Items":[
          {"Id":"m1","Name":"Predator: Badlands","Type":"Movie","ProductionYear":2025,"CommunityRating":7.4,
           "Container":"mkv","DateCreated":"2026-12-01T10:20:30.1234567Z","RunTimeTicks":64800000000,
           "ImageTags":{"Primary":"ptag"},"UserData":{"PlaybackPositionTicks":12000000000,"Played":false,"IsFavorite":true}},
          {"Id":"s1","Name":"Puffin Rock","Type":"Series","ImageTags":{}},
          {"Id":"e1","Name":"Baby Steps","Type":"Episode","SeriesId":"s1","SeriesName":"Puffin Rock",
           "SeriesPrimaryImageTag":"stag","ParentIndexNumber":2,"IndexNumber":5,"Container":"mov,mp4,m4a,3gp,3g2,mj2",
           "RunTimeTicks":4200000000,"ImageTags":{"Primary":"etag"},"UserData":{"PlaybackPositionTicks":0,"Played":true}},
          {"Id":"b1","Name":"Collection","Type":"BoxSet"},
          {"Name":"No id","Type":"Movie"}
        ],"TotalRecordCount":5}
        """#
        let entries = JellyfinClient.parseEntries(Data(json.utf8), server: server)
        XCTAssertEqual(entries.count, 3)

        let movie = entries[0]
        XCTAssertEqual(movie.item.kind, .movies)
        XCTAssertEqual(movie.item.itemId, "m1")
        XCTAssertEqual(movie.item.year, 2025)
        XCTAssertEqual(movie.item.rating, 7.4)
        XCTAssertEqual(movie.item.ext, "jellyfin:mkv")
        XCTAssertTrue(movie.item.playsOnApple)
        XCTAssertEqual(JellyfinClient.untag(movie.item.ext), "mkv")
        XCTAssertEqual(movie.item.poster, "\(server)/Items/m1/Images/Primary?maxWidth=400&quality=90&tag=ptag")
        XCTAssertEqual(movie.item.added, Date(timeIntervalSince1970: 1_796_120_430))
        XCTAssertEqual(movie.duration, 6480)
        XCTAssertEqual(movie.userData?.position, 1200)
        XCTAssertEqual(movie.userData?.favorite, true)

        XCTAssertEqual(entries[1].item.kind, .series)
        XCTAssertNil(entries[1].item.poster)

        let ep = entries[2]
        XCTAssertEqual(ep.item.kind, .series)
        XCTAssertEqual(ep.item.itemId, "s1")
        XCTAssertEqual(ep.item.name, "Puffin Rock")
        XCTAssertEqual(ep.item.poster, "\(server)/Items/s1/Images/Primary?maxWidth=400&quality=90&tag=stag")
        XCTAssertEqual(ep.episode?.id, "e1")
        XCTAssertEqual(ep.episode?.season, 2)
        XCTAssertEqual(ep.episode?.number, 5)
        XCTAssertEqual(ep.episode?.duration, 420)
        XCTAssertEqual(ep.userData?.played, true)
    }

    func testShowPageGroupsSeasonsWithSpecialsLast() {
        let show: [String: Any] = ["Id": "s1", "Name": "Puffin Rock", "Overview": "Puffins.", "Genres": ["Family", "Animation"],
                                   "BackdropImageTags": ["bd"], "ProductionYear": 2015,
                                   "People": [["Name": "Chris O'Dowd", "Type": "Actor"], ["Name": "Someone", "Type": "Director"]]]
        let eps = #"""
        {"Items":[
          {"Id":"e3","Name":"C","Type":"Episode","SeriesId":"s1","ParentIndexNumber":1,"IndexNumber":2},
          {"Id":"e1","Name":"A","Type":"Episode","SeriesId":"s1","ParentIndexNumber":1,"IndexNumber":1,
           "UserData":{"PlaybackPositionTicks":300000000,"Played":false}},
          {"Id":"e0","Name":"Special","Type":"Episode","SeriesId":"s1","ParentIndexNumber":0,"IndexNumber":1},
          {"Id":"e4","Name":"D","Type":"Episode","SeriesId":"s1","ParentIndexNumber":2,"IndexNumber":1}
        ]}
        """#
        let fallback = VodItem(kind: .series, itemId: "s1", name: "Puffin Rock", categoryId: "", poster: nil,
                               rating: nil, year: nil, added: nil, ext: nil)
        let entries = JellyfinClient.parseEntries(Data(eps.utf8), server: server)
        let (info, states) = JellyfinClient.seriesInfo(show, episodes: entries, server: server, fallback: fallback)
        XCTAssertEqual(info.seasons, [1, 2, 0])
        XCTAssertEqual(info.episodes[1]?.map(\.id), ["e1", "e3"])
        XCTAssertEqual(info.genre, "Family, Animation")
        XCTAssertEqual(info.cast, "Chris O'Dowd")
        XCTAssertEqual(info.releaseDate, "2015")
        XCTAssertEqual(info.backdrop, "\(server)/Items/s1/Images/Backdrop/0?maxWidth=1280&quality=90&tag=bd")
        XCTAssertEqual(states["e1"]?.position, 30)
    }

    /// The lists carry the title art and wide picture, so a title's page shows them right away.
    func testListItemsCarryLogoAndBackdrop() {
        let movie = JellyfinClient.entry([
            "Id": "m1", "Type": "Movie", "Name": "A", "ImageTags": ["Primary": "p", "Logo": "lt"], "BackdropImageTags": ["bt"],
        ], server: server)?.item
        XCTAssertEqual(movie?.logo, "\(server)/Items/m1/Images/Logo?maxWidth=600&quality=90&tag=lt")
        XCTAssertEqual(movie?.backdrop, "\(server)/Items/m1/Images/Backdrop/0?maxWidth=1280&quality=90&tag=bt")
        let show = JellyfinClient.entry([
            "Id": "e1", "Type": "Episode", "Name": "Pilot", "SeriesId": "s1", "SeriesName": "Show",
            "ParentLogoItemId": "s1", "ParentLogoImageTag": "sl", "ParentBackdropItemId": "s1", "ParentBackdropImageTags": ["sb"],
        ], server: server)?.item
        XCTAssertEqual(show?.logo, "\(server)/Items/s1/Images/Logo?maxWidth=600&quality=90&tag=sl")
        XCTAssertEqual(show?.backdrop, "\(server)/Items/s1/Images/Backdrop/0?maxWidth=1280&quality=90&tag=sb")
        let plain = JellyfinClient.entry(["Id": "m2", "Type": "Movie", "Name": "B"], server: server)?.item
        XCTAssertNil(plain?.logo)
        XCTAssertNil(plain?.backdrop)
    }

    func testMoviePageHasLogoAndCastThenCrew() {
        let movie: [String: Any] = [
            "Id": "m1", "Name": "Moana", "Type": "Movie", "OfficialRating": "PG", "RunTimeTicks": 64_200_000_000,
            "ImageTags": ["Primary": "pt", "Logo": "lt"],
            "People": [["Name": "John Musker", "Type": "Director"], ["Name": "Jared Bush", "Type": "Writer", "Role": "Screenplay"],
                       ["Name": "Auli'i Cravalho", "Type": "Actor", "Role": "Moana", "Id": "p1", "PrimaryImageTag": "t1"],
                       ["Name": "Some Producer", "Type": "Producer"]],
        ]
        let fallback = VodItem(kind: .movies, itemId: "m1", name: "Moana", categoryId: "", poster: nil,
                               rating: nil, year: nil, added: nil, ext: nil)
        let (info, _) = JellyfinClient.movieInfo(movie, server: server, fallback: fallback)
        XCTAssertEqual(info.logo, "\(server)/Items/m1/Images/Logo?maxWidth=600&quality=90&tag=lt")
        XCTAssertEqual(info.officialRating, "PG")
        XCTAssertEqual(info.duration, 6420)
        XCTAssertEqual(info.people?.map(\.name), ["Auli'i Cravalho", "John Musker", "Jared Bush"])
        XCTAssertEqual(info.people?.map(\.role), ["Moana", "Director", "Writer"])
        XCTAssertNotNil(info.people?.first?.image)
    }

    func testFileDetailsForThePlayer() {
        let o: [String: Any] = [
            "MediaSources": [[
                "Path": "/media/TV/Dora (2024)/Season 01/Dora S01E01.mkv",
                "Container": "mkv", "Size": 734_003_200, "Bitrate": 8_000_000,
                "MediaStreams": [
                    ["Type": "Video", "Codec": "h264", "Width": 1920, "Height": 1080],
                    ["Type": "Audio", "Codec": "ac3", "Channels": 6, "Language": "spa"],
                    ["Type": "Audio", "Codec": "aac", "Channels": 2, "Language": "eng", "IsDefault": true],
                ],
            ]],
        ]
        let info = JellyfinClient.mediaInfo(o)
        XCTAssertEqual(info.fileName, "Dora S01E01.mkv")
        XCTAssertEqual(info.path, "/media/TV/Dora (2024)/Season 01/Dora S01E01.mkv")
        XCTAssertEqual(info.videoCodec, "H264")
        XCTAssertEqual(info.width, 1920)
        XCTAssertEqual(info.audio, "AAC 2.0 · eng")
        XCTAssertEqual(JellyfinMediaInfo(path: #"D:\Shows\Bluey\Bluey S01E02.mp4"#).fileName, "Bluey S01E02.mp4")
        XCTAssertNil(JellyfinMediaInfo().fileName)
    }

    func testStreamChoice() {
        XCTAssertEqual(JellyfinClient.streamMode(container: "mov,mp4,m4a,3gp,3g2,mj2", preferEngine: false), .direct)
        XCTAssertEqual(JellyfinClient.streamMode(container: "mkv", preferEngine: false), .hls)
        XCTAssertEqual(JellyfinClient.streamMode(container: "jellyfin:mkv", preferEngine: false), .hls)
        XCTAssertEqual(JellyfinClient.streamMode(container: "jellyfin:", preferEngine: false), .direct)
        XCTAssertEqual(JellyfinClient.streamMode(container: "mkv", preferEngine: true), .direct)
        XCTAssertEqual(JellyfinClient.streamMode(container: nil, preferEngine: false), .direct)

        let p = playlist()
        let direct = JellyfinClient.streamURL(p, itemId: "m1", container: "jellyfin:mkv", mode: .direct, playSessionId: "ps", deviceId: "d")
        XCTAssertEqual(direct?.absoluteString,
                       "\(server)/Videos/m1/stream.mkv?DeviceId=d&MediaSourceId=m1&PlaySessionId=ps&api_key=tok&static=true")
        let mp4 = JellyfinClient.streamURL(p, itemId: "m1", container: "mov,mp4,m4a", mode: .direct, playSessionId: "ps", deviceId: "d")
        XCTAssertEqual(mp4?.pathExtension, "mp4")
        let hls = JellyfinClient.streamURL(p, itemId: "m1", container: "mkv", mode: .hls, playSessionId: "ps", deviceId: "d")
        XCTAssertEqual(hls?.path, "/Videos/m1/master.m3u8")
        XCTAssertEqual(hls?.pathExtension, "m3u8")
        // The engine planner sends MKV straight to AetherEngine.
        XCTAssertFalse(EnginePlanner.appleCanOpen(direct!))
    }

    func testGridQueryParameters() {
        var q = JellyfinLibraryQuery()
        XCTAssertTrue(q.isDefault)
        XCTAssertFalse(q.hasFilters)
        var p = q.parameters(kind: .movies, downloadedIds: [])
        XCTAssertEqual(p["IncludeItemTypes"], "Movie")
        XCTAssertEqual(p["SortBy"], "DateCreated,SortName")
        XCTAssertEqual(p["SortOrder"], "Descending")
        XCTAssertNil(p["Filters"])
        XCTAssertNil(p["Genres"])

        q.genres = ["Kids", "Animation"]
        q.years = [2021, 2020]
        q.tags = ["Disney"]
        q.unwatched = true
        q.favorites = true
        q.sort = .name
        q.descending = false
        XCTAssertTrue(q.hasFilters)
        p = q.parameters(kind: .series, downloadedIds: [])
        XCTAssertEqual(p["IncludeItemTypes"], "Series")
        XCTAssertEqual(p["Genres"], "Kids|Animation")
        XCTAssertEqual(p["Years"], "2021,2020")
        XCTAssertEqual(p["Tags"], "Disney")
        XCTAssertEqual(p["Filters"], "IsUnplayed,IsFavorite")
        XCTAssertEqual(p["SortBy"], "SortName")
        XCTAssertEqual(p["SortOrder"], "Ascending")
        XCTAssertNil(p["Ids"])

        var d = JellyfinLibraryQuery()
        d.downloaded = true
        XCTAssertEqual(d.parameters(kind: .movies, downloadedIds: ["a", "b"])["Ids"], "a,b")
        XCTAssertEqual(JellyfinSort.added.sortBy(.series), "DateLastContentAdded,SortName")
        XCTAssertEqual(JellyfinSort.name.orderTitles.ascending, "A to Z")
    }

    func testFiltersAndPosterMarks() {
        let filters = JellyfinClient.parseFilters(Data(#"{"Genres":["Kids","Action","Kids"],"Tags":["4K"],"Years":[2019,2024,"2021"],"OfficialRatings":["G"]}"#.utf8))
        XCTAssertEqual(filters.genres, ["Action", "Kids"])
        XCTAssertEqual(filters.years, [2024, 2021, 2019])
        XCTAssertEqual(filters.tags, ["4K"])
        XCTAssertEqual(JellyfinClient.parseTotal(Data(#"{"Items":[],"TotalRecordCount":312}"#.utf8)), 312)

        let json = #"""
        {"Items":[
          {"Id":"m1","Name":"Started","Type":"Movie","RunTimeTicks":60000000000,
           "UserData":{"PlaybackPositionTicks":30000000000,"Played":false,"PlayedPercentage":50}},
          {"Id":"m2","Name":"Seen","Type":"Movie","UserData":{"Played":true}},
          {"Id":"s1","Name":"Bluey","Type":"Series","UserData":{"Played":false,"UnplayedItemCount":3,"PlayedPercentage":40}},
          {"Id":"s2","Name":"Done","Type":"Series","UserData":{"Played":true,"UnplayedItemCount":0}}
        ]}
        """#
        let e = JellyfinClient.parseEntries(Data(json.utf8), server: server)
        XCTAssertEqual(e.count, 4)
        XCTAssertEqual(JellyfinPosterMark.of(e[0]), .unwatched)
        XCTAssertEqual(JellyfinPosterMark.progress(e[0]) ?? 0, 0.5, accuracy: 0.001)
        XCTAssertEqual(JellyfinPosterMark.of(e[1]), .none)
        XCTAssertNil(JellyfinPosterMark.progress(e[1]))
        XCTAssertEqual(JellyfinPosterMark.of(e[2]), .episodesLeft(3))
        XCTAssertEqual(JellyfinPosterMark.progress(e[2]) ?? 0, 0.4, accuracy: 0.001)
        XCTAssertEqual(JellyfinPosterMark.of(e[3]), .allWatched)
    }

    // MARK: Other libraries (home videos, music videos, mixed folders)

    func testOtherLibrariesSkipMoviesAndShows() {
        let json = #"""
        {"Items":[
          {"Id":"m","Name":"Movies","CollectionType":"movies"},
          {"Id":"t","Name":"Shows","CollectionType":"tvshows"},
          {"Id":"h","Name":"Home Videos","CollectionType":"homevideos","ImageTags":{"Primary":"abc"}},
          {"Id":"x","Name":"Stuff"},
          {"Id":"f","Name":"Mixed","CollectionType":"folders"},
          {"Id":"mu","Name":"Music","CollectionType":"music"},
          {"Id":"l","Name":"Live TV","CollectionType":"livetv"},
          {"Id":"b","Name":"Collections","CollectionType":"boxsets"},
          {"Id":"p","Name":"Playlists","CollectionType":"playlists"}
        ]}
        """#
        let libs = JellyfinClient.parseOtherLibraries(Data(json.utf8), server: server)
        XCTAssertEqual(libs.map(\.id), ["h", "x", "f", "mu"])
        XCTAssertEqual(libs[0].collectionType, "homevideos")
        XCTAssertEqual(libs[0].image, "\(server)/Items/h/Images/Primary?maxWidth=600&quality=90&tag=abc")
        XCTAssertNil(libs[1].collectionType)
        XCTAssertNil(libs[2].collectionType)  // "folders" = mixed content
        XCTAssertTrue(libs[0].playsHere)
        XCTAssertFalse(libs[3].playsHere)
        XCTAssertNotNil(libs[3].unsupportedText)
    }

    func testFolderPageSplitsFoldersAndVideos() {
        let json = #"""
        {"TotalRecordCount":7,"Items":[
          {"Id":"f1","Name":"Summer 2025","Type":"Folder","IsFolder":true,"ChildCount":64},
          {"Id":"f2","Name":"Trip","Type":"PhotoAlbum","IsFolder":true},
          {"Id":"v1","Name":"Beach day","Type":"Video","Container":"mp4","RunTimeTicks":6000000000,
           "UserData":{"PlaybackPositionTicks":1200000000,"Played":false,"IsFavorite":false}},
          {"Id":"v2","Name":"Concert","Type":"MusicVideo","Container":"mkv"},
          {"Id":"s1","Name":"A Show","Type":"Series","IsFolder":true},
          {"Id":"a1","Name":"Song","Type":"Audio"},
          {"Id":"p1","Name":"Photo","Type":"Photo"}
        ]}
        """#
        let page = JellyfinClient.parseFolderPage(Data(json.utf8), server: server)
        XCTAssertEqual(page.folders.map(\.id), ["f1", "f2"])
        XCTAssertEqual(page.folders[0].childCount, 64)
        XCTAssertEqual(page.videos.map(\.item.itemId), ["v1", "v2", "s1"])
        XCTAssertEqual(page.videos[0].item.kind, .movies)
        XCTAssertEqual(page.videos[0].item.ext, "jellyfin:mp4")
        XCTAssertEqual(page.videos[0].userData?.position, 120)
        XCTAssertEqual(page.videos[1].item.kind, .movies)  // music videos play like movies
        XCTAssertEqual(page.videos[2].item.kind, .series)  // a show inside a mixed folder opens its page
        XCTAssertEqual(page.total, 7)
        XCTAssertEqual(page.received, 7)
    }

    func testSecondMoviesLibraryIsListed() {
        let json = #"""
        {"Items":[
          {"Id":"m","Name":"Movies","CollectionType":"movies"},
          {"Id":"r","Name":"Random","CollectionType":"movies"},
          {"Id":"t","Name":"Shows","CollectionType":"tvshows"}
        ]}
        """#
        let libs = JellyfinClient.parseOtherLibraries(Data(json.utf8), server: server)
        XCTAssertEqual(libs.map(\.id), ["m", "r"])  // two Movies libraries: each gets its own page; the lone Shows doesn't
    }
}
