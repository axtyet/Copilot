import Foundation

enum RelatedAnimeChain {
    static let prequel = String(localized: "前传")
    static let sequel = String(localized: "续集")
    static let mainlineRelations: Set<String> = [prequel, sequel]

    private struct Node {
        let subjectID: Int
        let direction: String
    }

    static func selectRelatedAnime(
        _ relations: [BangumiRelationItem],
        currentSubjectID: Int
    ) -> [BangumiRelationItem] {
        var seen = Set<Int>()
        var result: [BangumiRelationItem] = []
        for relation in relations {
            let item = relation.item
            guard item.type == 2 else { continue }
            guard item.id != currentSubjectID else { continue }
            guard seen.insert(item.id).inserted else { continue }
            result.append(relation)
        }
        return result
    }

    static func resolve(
        currentSubjectID: Int,
        maxDepth: Int = 12,
        maxFetchCount: Int = 20,
        fetchRelations: @escaping @Sendable (Int) async -> [BangumiRelationItem]
    ) async -> [BangumiRelationItem] {
        guard maxDepth >= 1, maxFetchCount >= 1 else { return [] }

        var fetchCount = 1
        let rootRelations = await fetchRelations(currentSubjectID)
        let directRelations = selectRelatedAnime(rootRelations, currentSubjectID: currentSubjectID)

        var relationByID: [Int: BangumiRelationItem] = [:]
        for relation in directRelations where relationByID[relation.item.id] == nil {
            relationByID[relation.item.id] = relation
        }

        var mainlineDirection: [Int: String] = [:]
        var layers: [String: [[BangumiRelationItem]]] = [prequel: [], sequel: []]
        var directLayers: [String: [BangumiRelationItem]] = [prequel: [], sequel: []]
        var scheduled = Set<Int>()
        var frontier: [Node] = []

        for relation in rootRelations {
            let item = relation.item
            let direction = relation.relation
            guard mainlineRelations.contains(direction) else { continue }
            guard item.type == 2, item.id != currentSubjectID else { continue }

            let display: BangumiRelationItem
            if let existing = relationByID[item.id] {
                display = existing
            } else {
                let created = BangumiRelationItem(relation: direction, item: item)
                relationByID[item.id] = created
                display = created
            }

            if mainlineDirection[item.id] == nil {
                mainlineDirection[item.id] = direction
                directLayers[direction, default: []].append(display)
            }
            if scheduled.insert(item.id).inserted {
                frontier.append(Node(subjectID: item.id, direction: direction))
            }
        }
        for direction in mainlineRelations {
            if let layer = directLayers[direction], !layer.isEmpty {
                layers[direction, default: []].append(layer)
            }
        }

        var depth = 1
        while !frontier.isEmpty, depth < maxDepth, fetchCount < maxFetchCount {
            var nextFrontier: [Node] = []
            var nextLayers: [String: [BangumiRelationItem]] = [prequel: [], sequel: []]

            let budget = maxFetchCount - fetchCount
            let nodes = Array(frontier.prefix(budget))
            let fetched = await withTaskGroup(
                of: (Int, [BangumiRelationItem]).self,
                returning: [[BangumiRelationItem]].self
            ) { group in
                for (index, node) in nodes.enumerated() {
                    let subjectID = node.subjectID
                    group.addTask {
                        (index, await fetchRelations(subjectID))
                    }
                }
                var ordered = Array(repeating: [BangumiRelationItem](), count: nodes.count)
                for await (index, items) in group where ordered.indices.contains(index) {
                    ordered[index] = items
                }
                return ordered
            }
            fetchCount += nodes.count

            for (index, node) in nodes.enumerated() {
                for relation in fetched[index] {
                    let item = relation.item
                    guard relation.relation == node.direction else { continue }
                    guard item.type == 2, item.id != currentSubjectID else { continue }

                    let display: BangumiRelationItem
                    if let existing = relationByID[item.id] {
                        display = existing
                    } else {
                        let created = BangumiRelationItem(relation: node.direction, item: item)
                        relationByID[item.id] = created
                        display = created
                    }

                    if mainlineDirection[item.id] == nil {
                        mainlineDirection[item.id] = node.direction
                        nextLayers[node.direction, default: []].append(display)
                    }
                    if scheduled.insert(item.id).inserted {
                        nextFrontier.append(Node(subjectID: item.id, direction: node.direction))
                    }
                }
            }
            for direction in mainlineRelations {
                if let layer = nextLayers[direction], !layer.isEmpty {
                    layers[direction, default: []].append(layer)
                }
            }
            frontier = nextFrontier
            depth += 1
        }

        var result: [BangumiRelationItem] = []
        for layer in (layers[prequel] ?? []).reversed() {
            result.append(contentsOf: layer)
        }
        for layer in layers[sequel] ?? [] {
            result.append(contentsOf: layer)
        }
        result.append(contentsOf: directRelations.filter { mainlineDirection[$0.item.id] == nil })
        return result
    }
}
