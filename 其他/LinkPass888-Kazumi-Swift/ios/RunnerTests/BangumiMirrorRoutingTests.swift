import Foundation
import Testing
@testable import Runner

/// 访问加速三类线路的路由分类：条目（v0）/ 时间表与榜单（p1）/ 搜索（POST），
/// 带令牌与评论永远直连官方。
struct BangumiMirrorRoutingTests {
    private func url(_ text: String) throws -> URL {
        try #require(URL(string: text))
    }

    private func routed(
        _ text: String,
        method: String = "GET",
        requiresAuth: Bool = false,
        routes: BangumiAccelerationRoutes
    ) throws -> URL {
        BangumiAPI.routedURL(
            try url(text),
            method: method,
            requiresAuth: requiresAuth,
            routes: routes
        )
    }

    @Test("迁移默认：旧开关开走镜像那套，关走全直连")
    func migrationDefaults() {
        let mirror = BangumiAccelerationRoutes.migrated(legacyMirrorEnabled: true)
        #expect(mirror.subject == .kazumi)
        #expect(mirror.timeline == .kazumi)
        #expect(mirror.search == .agm)
        #expect(mirror.usesKazumiCache)

        let direct = BangumiAccelerationRoutes.migrated(legacyMirrorEnabled: false)
        #expect(direct.subject == .direct)
        #expect(direct.timeline == .direct)
        #expect(direct.search == .direct)
        #expect(!direct.usesKazumiCache)
    }

    @Test("条目类 v0 接口按条目线路改写，四条线路都行")
    func subjectEndpointsFollowSubjectRoute() throws {
        let cases = [
            "https://api.bgm.tv/v0/subjects/123",
            "https://api.bgm.tv/v0/subjects/123/subjects",
            "https://api.bgm.tv/v0/subjects/123/characters",
            "https://api.bgm.tv/v0/subjects/123/persons",
            "https://api.bgm.tv/v0/episodes?subject_id=123&offset=0&limit=100",
        ]
        let expectations: [(BangumiRoute, String)] = [
            (.direct, "api.bgm.tv"),
            (.kazumi, "api.kazumi.fyi"),
            (.agm, "api.agm.lat"),
            (.chii, "api.chii.sarl"),
        ]
        for (route, host) in expectations {
            let routes = BangumiAccelerationRoutes(
                subject: route, timeline: .direct, search: .direct
            )
            for text in cases {
                let source = try url(text)
                let result = try routed(text, routes: routes)
                #expect(result.host == host)
                let resultComponents = URLComponents(url: result, resolvingAgainstBaseURL: false)
                let sourceComponents = URLComponents(url: source, resolvingAgainstBaseURL: false)
                #expect(resultComponents?.percentEncodedPath == sourceComponents?.percentEncodedPath)
                #expect(resultComponents?.percentEncodedQuery == sourceComponents?.percentEncodedQuery)
            }
        }
    }

    @Test("时间表与榜单类 p1 接口只在直连与 kazumi 之间选")
    func timelineEndpointsFollowTimelineRoute() throws {
        let cases = [
            "https://next.bgm.tv/p1/subjects/123",
            "https://next.bgm.tv/p1/calendar",
            "https://next.bgm.tv/p1/trending/subjects?type=2&limit=24&offset=0",
        ]
        for text in cases {
            let direct = try routed(
                text,
                routes: BangumiAccelerationRoutes(
                    subject: .agm, timeline: .direct, search: .agm
                )
            )
            #expect(direct.host == "next.bgm.tv")

            let mirror = try routed(
                text,
                routes: BangumiAccelerationRoutes(
                    subject: .direct, timeline: .kazumi, search: .direct
                )
            )
            #expect(mirror.host == "api.kazumi.fyi")
        }
    }

    @Test("搜索 POST 无令牌按搜索线路走，带令牌永远直连官方")
    func searchFollowsSearchRouteUnlessAuthenticated() throws {
        let text = "https://api.bgm.tv/v0/search/subjects?limit=20&offset=0"
        let expectations: [(BangumiRoute, String)] = [
            (.direct, "api.bgm.tv"),
            (.agm, "api.agm.lat"),
            (.chii, "api.chii.sarl"),
        ]
        for (route, host) in expectations {
            let routes = BangumiAccelerationRoutes(
                subject: .direct, timeline: .direct, search: route
            )
            #expect(try routed(text, method: "POST", routes: routes).host == host)
            // 带令牌的搜索不许进第三方，选了哪条线路都一样。
            let authed = try routed(
                text, method: "POST", requiresAuth: true, routes: routes
            )
            #expect(authed == (try url(text)))
        }
    }

    @Test("评论三类永远直连官方，不受任何线路影响")
    func commentsAlwaysStayDirect() throws {
        let cases = [
            "https://next.bgm.tv/p1/subjects/123/comments?limit=20&offset=0",
            "https://next.bgm.tv/p1/episodes/456/comments",
            "https://next.bgm.tv/p1/characters/789/comments",
        ]
        let routes = BangumiAccelerationRoutes(
            subject: .agm, timeline: .kazumi, search: .chii
        )
        for text in cases {
            #expect(try routed(text, routes: routes) == (try url(text)))
            #expect(BangumiAPI.isCommentPath(try url(text).path))
        }
    }

    @Test("带令牌的请求永远直连官方")
    func authenticatedRequestsStayDirect() throws {
        let routes = BangumiAccelerationRoutes(
            subject: .agm, timeline: .kazumi, search: .agm
        )
        let cases = [
            "https://api.bgm.tv/v0/users/me/collections?subject_type=2",
            "https://api.bgm.tv/v0/subjects/123",
            "https://api.bgm.tv/v0/users/-/collections/123",
        ]
        for text in cases {
            let result = try routed(text, requiresAuth: true, routes: routes)
            #expect(result == (try url(text)))
        }
    }

    @Test("越界线路按直连处理，不发去提供不了这类服务的域名")
    func outOfClassRoutesFallBackToDirect() throws {
        // 搜索存了 kazumi、时间表存了 agm：都不是该类能选的。
        let routes = BangumiAccelerationRoutes(
            subject: .direct, timeline: .agm, search: .kazumi
        )
        let search = try routed(
            "https://api.bgm.tv/v0/search/subjects?limit=20&offset=0",
            method: "POST",
            routes: routes
        )
        #expect(search.host == "api.bgm.tv")
        let calendar = try routed("https://next.bgm.tv/p1/calendar", routes: routes)
        #expect(calendar.host == "next.bgm.tv")
    }

    @Test("非官方公开域与认不出的路径不改写")
    func unknownHostsAndPathsStayDirect() throws {
        let routes = BangumiAccelerationRoutes.migrated(legacyMirrorEnabled: true)
        let cache = "https://api.kazumi.fyi/kazumi/v1/popular/subjects?limit=10"
        #expect(try routed(cache, routes: routes) == (try url(cache)))
        let unknown = "https://api.bgm.tv/calendar"
        #expect(try routed(unknown, routes: routes) == (try url(unknown)))
    }

    @Test("服务分类：搜索 POST、p1、v0 各归其类")
    func serviceClassification() {
        #expect(
            BangumiAPI.serviceClass(method: "POST", path: "/v0/search/subjects") == .search
        )
        #expect(BangumiAPI.serviceClass(method: "GET", path: "/p1/calendar") == .timeline)
        #expect(
            BangumiAPI.serviceClass(method: "GET", path: "/p1/subjects/123") == .timeline
        )
        #expect(BangumiAPI.serviceClass(method: "GET", path: "/v0/episodes") == .subject)
        #expect(
            BangumiAPI.serviceClass(method: "POST", path: "/v0/users/-/collections/123")
                == .subject
        )
        #expect(BangumiAPI.serviceClass(method: "GET", path: "/calendar") == nil)
    }
}
