import XCTest
@testable import CoolapkKit

final class JSONAndAPITests: XCTestCase {
    func testJSONCoercesMixedTypes() throws {
        let data = Data(#"{"id":12345,"strId":"67890","flag":"1","extra":"{\"showCancelFollowMenu\":1}"}"#.utf8)
        let json = try JSON(data: data)
        XCTAssertEqual(json.id.identifier, "12345")
        XCTAssertEqual(json.strId.int, 67890)
        XCTAssertTrue(json.flag.bool)
        XCTAssertEqual(json.extra.parsed.showCancelFollowMenu.int, 1)
    }

    func testPageTargetUnwrapsCoolapkLink() {
        XCTAssertEqual(API.pageTarget(from: "/page?url=V9_HOME_TAB_RANKING&title=热榜"), "V9_HOME_TAB_RANKING")
        XCTAssertEqual(API.pageTarget(from: "#/topic/tagList?type=hot"), "/topic/tagList?type=hot")
    }

    func testRowsGroupsGoodsAndSkipsAds() throws {
        let raw = Data("""
        [
          {"entityType":"card","entityTemplate":"adCard","title":"广告"},
          {"entityType":"pear_goods","id":"1","title":"商品A","goods_promo_price":99.5},
          {"entityType":"pear_goods","id":"2","title":"商品B","goods_promo_price":199},
          {"entityType":"feed","id":1001,"username":"测试","message":"你好酷安"}
        ]
        """.utf8)
        let items = try JSON(data: raw).array
        let rows = API.rows(from: items)
        XCTAssertEqual(rows.count, 2)
        if case let .goods(_, list) = rows[0] {
            XCTAssertEqual(list.count, 2)
            XCTAssertEqual(list[0].price, "¥99.50")
        } else {
            XCTFail("Expected grouped goods row")
        }
        if case let .feed(feed) = rows[1] {
            XCTAssertEqual(feed.id, "1001")
        } else {
            XCTFail("Expected feed row")
        }
    }

    func testProductSubTabsTopicCapabilitiesAndAppRatingParsing() throws {
        let productData = Data("""
        {
          "id": 4062,
          "title": "小米15",
          "allow_rate": 1,
          "subTab": [
            {
              "page_name": "1",
              "title": "续航",
              "is_subtab": 1,
              "is_open": 1,
              "rule": {"min": "2", "max": "17"}
            },
            {
              "page_name": "2",
              "title": "跑分",
              "is_subtab": 1,
              "is_open": 1,
              "rule": {
                "antutu_score": {"min": "100000", "max": "4000000"},
                "geek_bench_single_score": {"min": "500", "max": "4000"},
                "3d_mark_score": {"min": "1000", "max": "15000"}
              }
            },
            {
              "page_name": "4",
              "title": "样张",
              "is_subtab": 1,
              "is_open": 1
            }
          ]
        }
        """.utf8)
        let product = ProductItem(json: try JSON(data: productData))
        XCTAssertTrue(product.allowRate)
        XCTAssertEqual(product.subTabs.count, 3)
        XCTAssertEqual(product.subTabs[0].pageName, "1")
        XCTAssertEqual(product.subTabs[0].rule?.min, "2")
        XCTAssertEqual(product.subTabs[0].rule?.max, "17")
        XCTAssertEqual(product.subTabs[1].rule?.antutuScore?.maxValue, 4_000_000)
        XCTAssertEqual(product.subTabs[1].rule?.threeDMarkScore?.minValue, 1_000)
        XCTAssertEqual(product.subTabs[2].title, "样张")

        let topicData = Data("""
        {
          "id": 88,
          "title": "#小米15#",
          "allow_rate": 1,
          "open_rate": 1,
          "bind_product_id": 4062
        }
        """.utf8)
        let topic = TopicItem(json: try JSON(data: topicData))
        XCTAssertTrue(topic.allowRate)
        XCTAssertTrue(topic.openRate)
        XCTAssertEqual(topic.bindProductID, "4062")

        let appData = Data("""
        {"id": 291821, "title": "酷安", "allow_rating": 0}
        """.utf8)
        let app = AppItem(json: try JSON(data: appData))
        XCTAssertFalse(app.allowRating)
    }

    func testPagePublishMetadataAndTopicRecommendationsExtraction() throws {
        let rawItems = try JSON(data: Data("""
        [
          {
            "entityType": "card",
            "entityTemplate": "configCard",
            "pageTitle": "小米15摄影专区",
            "extraDataArr": {
              "fabTargetNode": "topic-小米15摄影",
              "cardPageName": "V15_TOPIC_PHOTO"
            }
          },
          {
            "entityType": "card",
            "entityTemplate": "fabCard",
            "title": "发布摄影作品",
            "url": "#/feed/create?type=tag&tag=小米15摄影"
          }
        ]
        """.utf8)).array
        let meta = API.extractPagePublishMetadata(
            from: rawItems,
            link: "#/feed/ershouList?filterTag=手机&dyhId=12",
            extra: [:]
        )
        XCTAssertEqual(meta.fabTargetNode, "topic-小米15摄影")
        XCTAssertEqual(meta.cardPageName, "V15_TOPIC_PHOTO")
        XCTAssertEqual(meta.pageTitle, "小米15摄影专区")
        XCTAssertEqual(meta.fabTitle, "发布摄影作品")
        XCTAssertEqual(meta.filterTag, "手机")
        XCTAssertEqual(meta.dyhID, "12")
        XCTAssertTrue(meta.isErshouPage)

        let initJSON = try JSON(data: Data("""
        {
          "data": [
            {
              "entityId": 36839,
              "extraData": {
                "default": ["数码好物", "每日一拍"],
                "7---小米15---续航": ["续航实测"]
              }
            }
          ]
        }
        """.utf8))
        let rec = API.parseTopicRecommendations(from: initJSON)
        XCTAssertEqual(rec.recommended, ["数码好物", "每日一拍"])
        XCTAssertEqual(rec.rules.count, 1)
        XCTAssertEqual(rec.rules[0].nodeType, "7")
        XCTAssertEqual(rec.rules[0].nodeName, "小米15")
        XCTAssertEqual(rec.rules[0].keyword, "续航")
        XCTAssertEqual(rec.rules[0].topics, ["续航实测"])
    }

    func testBuildCreateFeedFormAcrossPublishModes() throws {
        // 1. Sample photo subTab "4" with empty tsubdata (must still include tsubid="4")
        let sampleForm = try API.buildCreateFeedForm(request: FeedPublishRequest(
            kind: .feed,
            message: "夜景样张",
            pictures: ["https://image.coolapk.com/sample1.jpg"],
            targetType: "product_phone",
            targetID: "4062",
            subTabID: "4"
        ))
        XCTAssertEqual(sampleForm["type"], "feed")
        XCTAssertEqual(sampleForm["targetType"], "product_phone")
        XCTAssertEqual(sampleForm["targetId"], "4062")
        XCTAssertEqual(sampleForm["tsubid"], "4")
        XCTAssertNil(sampleForm["tsubdata"])

        // Without pictures, subTab "3"/"4" throws validation error
        XCTAssertThrowsError(try API.buildCreateFeedForm(request: FeedPublishRequest(
            kind: .feed,
            message: "缺图测试",
            pictures: [],
            targetType: "product_phone",
            targetID: "4062",
            subTabID: "3"
        )))

        // 2. APK target auto-promotes to comment
        let apkForm = try API.buildCreateFeedForm(request: FeedPublishRequest(
            kind: .feed,
            message: "很好用",
            targetType: "apk",
            targetID: "291821"
        ))
        XCTAssertEqual(apkForm["type"], "comment")
        XCTAssertEqual(apkForm["targetType"], "apk")
        XCTAssertEqual(apkForm["targetId"], "291821")

        // 3. Article mode
        let articleForm = try API.buildCreateFeedForm(request: FeedPublishRequest(
            kind: .article,
            message: "[{\"type\":\"text\",\"message\":\"正文\"}]",
            targetType: "tag",
            targetID: "小米15",
            messageTitle: "图文评测",
            messageCover: "https://image.coolapk.com/cover.jpg",
            originalType: 2
        ))
        XCTAssertEqual(articleForm["is_html_article"], "1")
        XCTAssertEqual(articleForm["message_title"], "图文评测")
        XCTAssertEqual(articleForm["message_cover"], "https://image.coolapk.com/cover.jpg")
        XCTAssertEqual(articleForm["original_type"], "2")

        // 4. Rating mode
        let ratingForm = try API.buildCreateFeedForm(request: FeedPublishRequest(
            kind: .rating,
            message: "手感不错",
            targetType: "product_phone",
            targetID: "4062",
            rating: FeedRatingDraft(score: 5, buyStatus: true, commentGood: "屏幕细腻")
        ))
        XCTAssertEqual(ratingForm["type"], "rating")
        XCTAssertEqual(ratingForm["rating_score_1"], "5")
        XCTAssertEqual(ratingForm["buy_status"], "1")
        XCTAssertEqual(ratingForm["comment_good"], "屏幕细腻")

        // 5. Ershou mode
        let ershouForm = try API.buildCreateFeedForm(request: FeedPublishRequest(
            kind: .ershou,
            message: "箱说全",
            pictures: ["https://image.coolapk.com/es1.jpg"],
            targetType: "product_phone",
            targetID: "4062",
            secondHand: FeedSecondHandDraft(
                productTitle: "小米15 16+512",
                price: "3599",
                isFaceDeal: true,
                dealType: 2,
                ershouProductID: "4062",
                linkURL: "https://h5.m.goofish.com/item?id=123",
                city: "上海",
                province: "上海",
                location: "上海市"
            )
        ))
        XCTAssertEqual(ershouForm["type"], "ershou")
        XCTAssertEqual(ershouForm["message_title"], "小米15 16+512")
        XCTAssertEqual(ershouForm["product_title"], "小米15 16+512")
        XCTAssertEqual(ershouForm["productId"], "4062")
        XCTAssertEqual(ershouForm["product_price"], "3599")
        XCTAssertEqual(ershouForm["is_face_deal"], "1")
        XCTAssertEqual(ershouForm["isFaceDeal"], "1")
        XCTAssertEqual(ershouForm["dealType"], "2")
        XCTAssertEqual(ershouForm["ershou_product_id"], "4062")
        XCTAssertEqual(ershouForm["link_url"], "https://h5.m.goofish.com/item?id=123")
        XCTAssertEqual(ershouForm["linkUrl"], "https://h5.m.goofish.com/item?id=123")
        XCTAssertEqual(ershouForm["link"], "https://h5.m.goofish.com/item?id=123")
        XCTAssertEqual(ershouForm["is_link"], "1")
        XCTAssertEqual(ershouForm["isLink"], "1")
        XCTAssertEqual(ershouForm["link_source"], "闲鱼")
        XCTAssertEqual(ershouForm["linkSource"], "闲鱼")
        XCTAssertEqual(ershouForm["city"], "上海")
        XCTAssertEqual(ershouForm["province"], "上海")
        XCTAssertEqual(ershouForm["location"], "上海市")
        XCTAssertEqual(ershouForm["location_city"], "上海市")
        XCTAssertEqual(ershouForm["location_country"], "中国")
        XCTAssertEqual(ershouForm["long_location"], "中国 +上海 +上海市")

        // Missing location throws for ershou
        XCTAssertThrowsError(try API.buildCreateFeedForm(request: FeedPublishRequest(
            kind: .ershou,
            message: "无定位",
            secondHand: FeedSecondHandDraft(productTitle: "测试机型", price: "1000")
        )))

        let productFeedForm = try API.buildCreateFeedForm(request: FeedPublishRequest(
            kind: .feed,
            message: "体验不错",
            targetType: "product_phone",
            targetID: "4062"
        ))
        XCTAssertEqual(productFeedForm["targetType"], "product_phone")
        XCTAssertEqual(productFeedForm["targetId"], "4062")
        XCTAssertEqual(productFeedForm["productId"], "4062")

        // 6. Answer mode
        let answerForm = try API.buildCreateFeedForm(request: FeedPublishRequest(
            kind: .answer,
            message: "推荐选大内存版",
            questionID: "75000001"
        ))
        XCTAssertEqual(answerForm["type"], "answer")
        XCTAssertEqual(answerForm["fid"], "75000001")
    }

    func testSecondHandAndSearchTargetParsing() throws {
        let brandJSON = try JSON(data: Data("""
        {
          "data": [
            {
              "id": 0,
              "title": "商品类型",
              "type": "ershouType",
              "entityType": "ershouBrand",
              "ershouTypeId": 100,
              "entities": {
                "101": { "id": 101, "title": "电脑整机", "entityType": "mainErshouType" },
                "100": { "id": 100, "title": "手机", "entityType": "mainErshouType" }
              }
            },
            {
              "id": 1016,
              "title": "小米",
              "type": "recommend",
              "entityType": "ershouBrand",
              "ershouTypeId": 100
            }
          ]
        }
        """.utf8))
        let brands = API.parseSecondHandBrands(from: brandJSON.data.array)
        XCTAssertEqual(brands.count, 2)
        XCTAssertTrue(brands[0].isCategoryType)
        XCTAssertEqual(brands[0].children.map(\.title), ["手机", "电脑整机"])
        XCTAssertEqual(brands[0].children[0].typeID, "100")
        XCTAssertEqual(brands[1].id, "1016")
        XCTAssertEqual(brands[1].typeID, "100")

        let prodJSON = try JSON(data: Data("""
        {
          "data": [
            { "entityType": "card", "entityTemplate": "productGroupTitle", "title": "小米" },
            { "id": 5754, "title": "小米18", "entityType": "product", "entityTemplate": "ershouProduct" }
          ]
        }
        """.utf8))
        let prods = API.parseSecondHandProducts(from: prodJSON.data.array)
        XCTAssertEqual(prods.count, 1)
        XCTAssertEqual(prods[0].title, "小米18")
        XCTAssertEqual(prods[0].productID, "5754")

        let apkJSON = try JSON(data: Data("""
        { "id": 99999, "targetId": 4599, "title": "酷安", "entityType": "apk" }
        """.utf8))
        XCTAssertEqual(AppItem(json: apkJSON).id, "4599")

        let realApkDetailJSON = try JSON(data: Data("""
        { "id": 4599, "entityId": 4599, "target_id": "1000004599", "title": "酷安", "entityType": "apk" }
        """.utf8))
        XCTAssertEqual(AppItem(json: realApkDetailJSON).id, "4599")
    }

    func testGoodsURLNormalizationProductCategoryAndErshouFormValidation() throws {
        XCTAssertEqual(coolapkNormalizedGoodsURL("jingfen.jd.com/detail/123"), "https://jingfen.jd.com/detail/123")
        XCTAssertEqual(coolapkNormalizedGoodsURL("//item.jd.com/456.html"), "https://item.jd.com/456.html")
        XCTAssertEqual(coolapkNormalizedGoodsURL("https://example.com/a"), "https://example.com/a")

        let goodsJSON = try JSON(data: Data("""
        {
          "entityType": "pear_goods",
          "id": 987,
          "goods_title": "测试好物",
          "goods_url": "jingfen.jd.com/detail/987"
        }
        """.utf8))
        let prepared = FeedGoodsPreparedItem(json: goodsJSON)
        XCTAssertEqual(prepared.url, "https://jingfen.jd.com/detail/987")
        XCTAssertEqual(prepared.mallURL, "https://jingfen.jd.com/detail/987")

        let productJSON = try JSON(data: Data("""
        {
          "id": 4106,
          "title": "Apple Watch Series 10",
          "category_id": 1005,
          "second_category_id": 1042
        }
        """.utf8))
        let watch = ProductItem(json: productJSON)
        XCTAssertEqual(watch.categoryID, "1005")
        XCTAssertEqual(watch.secondCategoryID, "1042")

        XCTAssertThrowsError(try API.buildCreateFeedForm(request: FeedPublishRequest(
            kind: .ershou,
            message: "出闲置",
            secondHand: FeedSecondHandDraft(
                productTitle: "未知闲置",
                price: "3999",
                ershouTypeID: "",
                ershouProductID: "",
                city: "北京"
            )
        )))

        let ershouForm = try API.buildCreateFeedForm(request: FeedPublishRequest(
            kind: .ershou,
            message: "出闲置",
            secondHand: FeedSecondHandDraft(
                productTitle: "小米18",
                price: "3999",
                ershouTypeID: "1000",
                ershouProductID: "5754",
                productConfigData: "{\"configTitle\":\"16GB+512GB\",\"ram\":\"16GB\",\"rom\":\"512GB\"}",
                city: "北京"
            )
        ))
        XCTAssertEqual(ershouForm["ershouTypeId"], "1000")
        XCTAssertEqual(ershouForm["ershou_type_id"], "1000")
        XCTAssertEqual(ershouForm["ershou_type"], "1000")
        XCTAssertEqual(ershouForm["ershouProductId"], "5754")
        XCTAssertEqual(ershouForm["ershou_product_id"], "5754")
        XCTAssertEqual(ershouForm["targetType"], "product_phone")
        XCTAssertEqual(ershouForm["targetId"], "5754")
        XCTAssertEqual(ershouForm["productId"], "5754")
        XCTAssertEqual(ershouForm["product_config_data"], "{\"configTitle\":\"16GB+512GB\",\"ram\":\"16GB\",\"rom\":\"512GB\"}")
        XCTAssertEqual(ershouForm["deal_type"], "0")

        // Preserves tag target when posting generic category second-hand item inside a topic
        let topicErshouForm = try API.buildCreateFeedForm(request: FeedPublishRequest(
            kind: .ershou,
            message: "出相机",
            targetType: "tag",
            targetID: "9988",
            secondHand: FeedSecondHandDraft(
                productTitle: "索尼A7M4",
                price: "12000",
                ershouTypeID: "105",
                productConfigData: SecondHandConfigOptionGroup.serializedConfigDataJSON(purity: "9新", extras: ["包邮", "箱说全"]),
                city: "杭州"
            )
        ))
        XCTAssertEqual(topicErshouForm["ershouTypeId"], "105")
        XCTAssertEqual(topicErshouForm["ershou_type"], "105")
        XCTAssertEqual(topicErshouForm["targetType"], "tag")
        XCTAssertEqual(topicErshouForm["targetId"], "9988")
        XCTAssertEqual(topicErshouForm["productId"], "")
        XCTAssertEqual(topicErshouForm["product_config_data"], "{\"extra\":\"包邮,箱说全\",\"purity\":\"成色：9新\"}")
    }

    func testSecondHandDigitalCatalogVersionAndConfigParsing() throws {
        // 1. ProductConfigVariant serialization
        let cfgJSON = try JSON(data: Data("""
        {
          "id": 3974,
          "title": "24GB+1TB",
          "price": 3599,
          "ram": "24",
          "rom": "1TB"
        }
        """.utf8))
        let variant = ProductConfigVariant(json: cfgJSON, index: 0)
        XCTAssertEqual(variant.ram, "24GB")
        XCTAssertEqual(variant.rom, "1TB")
        XCTAssertEqual(variant.serializedConfigDataJSON(), "{\"configTitle\":\"24GB+1TB\",\"ram\":\"24GB\",\"rom\":\"1TB\"}")

        // 2. /v6/product/categoryList parsing (skips id=0 "热门" and deduplicates "其他")
        let catListJSON = try JSON(data: Data("""
        {
          "data": [
            {
              "id": 0,
              "title": "热门",
              "url": "/product/categoryDetailList?type=category&id=0&showMode=0"
            },
            {
              "id": 1000,
              "title": "手机",
              "url": "/product/categoryDetailList?type=category&id=1000&showMode=0"
            },
            {
              "id": 1005,
              "title": "穿戴设备",
              "url": "/product/categoryDetailList?type=category&id=1005",
              "secondCategoryRows": [
                {
                  "id": 1042,
                  "title": "手表",
                  "url": "/page?url=%2Fproduct%2FcategoryDetailList%3Ftype%3Dcategory%26id%3D1042%26isSecondCategory%3D1%26showMode%3D0"
                },
                {
                  "id": 1005,
                  "title": "其他",
                  "url": "/page?url=%2Fproduct%2FcategoryDetailList%3Ftype%3Dcategory%26id%3D1005%26filterOther%3Dtrue%26showMode%3D0"
                }
              ]
            }
          ]
        }
        """.utf8))
        let cats = API.parseSecondHandDigitalCategories(from: catListJSON.data.array)
        XCTAssertEqual(cats.count, 2)
        XCTAssertEqual(cats[0].categoryID, "1000")
        XCTAssertFalse(cats[0].isSecondCategory)
        XCTAssertEqual(cats[1].subCategories.count, 2)
        XCTAssertEqual(cats[1].subCategories[0].categoryID, "1042")
        XCTAssertTrue(cats[1].subCategories[0].isSecondCategory)
        XCTAssertEqual(cats[1].subCategories[1].categoryID, "1005")
        XCTAssertNotEqual(cats[1].subCategories[1].id, cats[1].id)

        // 3. /product/categoryDetailList brand + product parsing, and seriesList separation
        let detailJSON = try JSON(data: Data("""
        {
          "data": [
            {
              "entityType": "card",
              "entityTemplate": "iconGridHorizonCard",
              "entities": [
                {
                  "id": 1016,
                  "title": "小米",
                  "url": "/product/seriesList?showTab=1&type=brand&id=1016&category_id=1000&showMode=0"
                }
              ]
            },
            {
              "entityType": "product",
              "id": 3254,
              "title": "Redmi K60 至尊版"
            }
          ]
        }
        """.utf8))
        let parsedDetail = API.parseSecondHandCategoryDetail(from: detailJSON.data.array, categoryID: "1000")
        XCTAssertEqual(parsedDetail.brands.count, 1)
        XCTAssertTrue(parsedDetail.series.isEmpty)
        XCTAssertEqual(parsedDetail.brands[0].id, "1016")
        XCTAssertEqual(parsedDetail.brands[0].categoryID, "1000")
        XCTAssertEqual(parsedDetail.products.count, 1)
        XCTAssertEqual(parsedDetail.products[0].productID, "3254")
        XCTAssertEqual(parsedDetail.products[0].typeID, "1000")

        let brandSeriesJSON = try JSON(data: Data("""
        {
          "data": [
            {
              "entityType": "card",
              "entityTemplate": "iconTabLinkGridCard",
              "entities": [
                {
                  "id": 0,
                  "title": "全部",
                  "entityType": "productSeries",
                  "url": "/page?url=%2Fproduct%2FseriesList%3Ftype%3Dbrand%26id%3D1016%26category_id%3D1000"
                },
                {
                  "id": 1016,
                  "title": "小米",
                  "entityType": "productSeries",
                  "url": "/page?url=%2Fproduct%2FseriesList%3Ftype%3Dseries%26id%3D1016%26category_id%3D1000"
                },
                {
                  "id": 1141,
                  "title": "MIX系列",
                  "entityType": "productSeries",
                  "url": "/page?url=%2Fproduct%2FseriesList%3Ftype%3Dseries%26id%3D1141%26category_id%3D1000"
                }
              ]
            },
            {
              "entityType": "product",
              "id": 5754,
              "title": "小米18"
            }
          ]
        }
        """.utf8))
        let parsedBrandSeries = API.parseSecondHandCategoryDetail(
            from: brandSeriesJSON.data.array,
            categoryID: "1000",
            currentBrandID: "1016",
            currentTitle: "小米"
        )
        XCTAssertTrue(parsedBrandSeries.brands.isEmpty)
        XCTAssertEqual(parsedBrandSeries.series.map(\.title), ["MIX系列"])
        XCTAssertEqual(parsedBrandSeries.products.count, 1)

        // 4. /v6/erShou/config parsing (`option` & `data`)
        let cfgOptionsJSON = try JSON(data: Data("""
        {
          "data": [
            { "key": "purity", "title": "成色", "checkBox": 1, "option": ["全新", "99新", "95新", "9新"] },
            { "key": "extra", "title": "选填项", "checkBox": 0, "data": ["包邮", "有发票", "无拆修"] }
          ]
        }
        """.utf8))
        let groups = API.parseSecondHandTypeConfigs(from: cfgOptionsJSON.data.array)
        XCTAssertEqual(groups.count, 2)
        XCTAssertEqual(groups[0].key, "purity")
        XCTAssertTrue(groups[0].isSingleSelect)
        XCTAssertEqual(groups[0].options, ["全新", "99新", "95新", "9新"])
        XCTAssertEqual(groups[1].key, "extra")
        XCTAssertFalse(groups[1].isSingleSelect)

        // 5. Xianyu / Jiaoyimao share snippet URL extraction & source detection
        let extracted = API.normalizedSecondHandTradeURL(from: "【闲鱼】https://m.tb.cn/h.jDVA6Pu?tk=tqct6pmHVOm 「我在闲鱼发布了【小米15】」")
        XCTAssertEqual(extracted, "https://m.tb.cn/h.jDVA6Pu?tk=tqct6pmHVOm")
        XCTAssertEqual(API.secondHandLinkSource(for: extracted), "闲鱼")
        XCTAssertEqual(API.secondHandLinkSource(for: "https://m.jiaoyimao.com/goods/123"), "交易猫")
    }
}
