import XCTest
@testable import NovelReader

/// D-59 封面搜图换源：Bing/360 解析、关键词清洗、
/// Openverse 匿名 page_size 上限、http 升级（不真联网）。
final class Wave23CoverFixTests: XCTestCase {

    func testParseBing() {
        let html = """
        <a class="iusc" m="{&quot;murl&quot;:&quot;http://img.example.com/cover.jpg&quot;,&quot;turl&quot;:&quot;https://ts1.mm.bing.net/th?id=OIP.x&amp;pid=15.1&quot;,&quot;t&quot;:&quot;天道方程式_百度百科&quot;}"></a>
        <a class="iusc" m="{&quot;murl&quot;:&quot;https://img.example.com/b.jpg&quot;,&quot;turl&quot;:&quot;https://ts2.mm.bing.net/th?id=OIP.y&quot;,&quot;t&quot;:&quot;封面二&quot;}"></a>
        <a class="iusc" m="{&quot;murl&quot;:&quot;http://img.example.com/cover.jpg&quot;,&quot;t&quot;:&quot;重复&quot;}"></a>
        <a class="iusc" m="{坏块}"></a>
        """
        let results = CoverSearchService.parseBing(html)
        XCTAssertEqual(results.count, 2)
        XCTAssertEqual(results.first?.source, "Bing")
        XCTAssertEqual(results.first?.title, "天道方程式_百度百科")
        // http 原图升级 https（ATS）
        XCTAssertEqual(results.first?.imageURL.absoluteString,
                       "https://img.example.com/cover.jpg")
        XCTAssertEqual(results.first?.thumbnailURL.absoluteString,
                       "https://ts1.mm.bing.net/th?id=OIP.x&pid=15.1")
    }

    func testParseSo360() {
        let json = """
        {"total":2,"list":[
          {"id":"1","title":"斗破苍穹封面",
           "img":"http://www.kfzimg.com/a_b.jpg",
           "thumb":"https://p0.ssl.qhimgs1.com/t01.jpg"},
          {"id":"2","title":"无图"},
          {"id":"3","title":"重复","img":"http://www.kfzimg.com/a_b.jpg"}
        ]}
        """
        let results = CoverSearchService.parseSo360(Data(json.utf8))
        XCTAssertEqual(results.count, 1)
        XCTAssertEqual(results.first?.source, "360 图片")
        XCTAssertEqual(results.first?.imageURL.absoluteString,
                       "https://www.kfzimg.com/a_b.jpg")
    }

    func testCleanedQueryStripsBracketSuffixes() {
        XCTAssertEqual(
            CoverSearchService.cleanedQuery("天道方程式（校对）"),
            "天道方程式")
        XCTAssertEqual(
            CoverSearchService.cleanedQuery("《斗破苍穹》【精校版】"),
            "斗破苍穹")
        XCTAssertEqual(
            CoverSearchService.cleanedQuery("诡秘之主 (完结) 爱潜水的乌贼"),
            "诡秘之主 爱潜水的乌贼")
        // 清洗后为空回落原词
        XCTAssertEqual(CoverSearchService.cleanedQuery("（校对）"),
                       "（校对）")
    }

    func testQueryVariantsOrderAndDedup() {
        XCTAssertEqual(
            CoverSearchService.queryVariants("天道方程式（校对）"),
            ["天道方程式 小说封面", "天道方程式", "天道方程式（校对）"])
        XCTAssertEqual(
            CoverSearchService.queryVariants("三体"),
            ["三体 小说封面", "三体"])
    }

    func testOpenverseAnonymousPageSizeCap() {
        // 匿名 page_size 上限 20，30 返回 401（D-59 定案）
        let url = CoverSearchService.openverseURL(query: "三体")
        XCTAssertTrue(url?.absoluteString.contains("page_size=20")
                      == true)
    }

    func testUpgradedURL() {
        XCTAssertEqual(
            CoverSearchService.upgradedURL("http://a.com/x.jpg")?
                .absoluteString,
            "https://a.com/x.jpg")
        XCTAssertEqual(
            CoverSearchService.upgradedURL("https://a.com/x.jpg")?
                .absoluteString,
            "https://a.com/x.jpg")
        XCTAssertNil(CoverSearchService.upgradedURL("ftp://a.com/x.jpg"))
        XCTAssertNil(CoverSearchService.upgradedURL("不是地址"))
    }

    func testBingAndSo360URLsEncodeQuery() {
        let bing = CoverSearchService.bingURL(query: "天道方程式 小说封面")
        XCTAssertTrue(bing?.absoluteString
            .contains("bing.com/images/search") == true)
        XCTAssertFalse(bing?.absoluteString.contains(" ") == true)
        let so = CoverSearchService.so360URL(query: "斗破苍穹")
        XCTAssertTrue(so?.absoluteString.contains("image.so.com")
                      == true)
    }
}
