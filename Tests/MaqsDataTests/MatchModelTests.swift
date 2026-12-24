import CoreLocation
import Foundation
import Testing
@testable import MaqsData

@Suite struct MatchModelTests {
    private func fix(accuracy: Double = 5, course: Double? = nil, speed: Double? = nil) -> PositionFix {
        PositionFix(coordinate: RoadNetwork.origin, accuracy: accuracy, time: .init(timeIntervalSinceReferenceDate: 0),
                    course: course, speed: speed)
    }

    @Test("roads are looked for within twice the accuracy, at least 30 m and at most 100 m",
          arguments: [(0, 30), (15, 30), (15.5, 31), (40, 80), (50, 100), (1_000, 100)] as [(Double, Double)])
    func reach(accuracy: Double, expected: Double) {
        #expect(MatchModel.reach(accuracy: accuracy) == expected)
    }

    @Test("a road just ridden is looked for further away, never less far", arguments: [0.0, 5, 10, 15, 24, 25, 60, 500])
    func heldReach(accuracy: Double) {
        let held = MatchModel.heldReach(accuracy: accuracy)
        #expect(held >= MatchModel.reach(accuracy: accuracy) && held <= 100)
        #expect(held >= min(100, 4 * accuracy))
    }

    @Test func aRoadCostsMoreTheFurtherAwayItIs() {
        let costs = [0.0, 5, 10, 20, 40].map { MatchModel.roadCost(distance: $0, heading: 0, fix: fix()) }
        #expect(costs.first == 0)
        #expect(costs == costs.sorted() && Set(costs).count == costs.count)
        // An error of 5 m is the least that is believed, whatever the receiver states.
        #expect(MatchModel.roadCost(distance: 10, heading: 0, fix: fix(accuracy: 1)) == costs[2])
        #expect(MatchModel.roadCost(distance: 10, heading: 0, fix: fix(accuracy: 10)) < costs[2])
    }

    @Test func aCourseAgainstTheRoadCosts() {
        let moving = fix(course: 350, speed: 10)
        let along = MatchModel.roadCost(distance: 0, heading: 350, fix: moving)
        let slightly = MatchModel.roadCost(distance: 0, heading: 10, fix: moving)
        let across = MatchModel.roadCost(distance: 0, heading: 80, fix: moving)
        let against = MatchModel.roadCost(distance: 0, heading: 170, fix: moving)
        #expect(along == 0)
        #expect(slightly > along && slightly < across)
        // Beyond a right angle or so it is simply wrong.
        #expect(across == against)
    }

    @Test("a course counts only above 3 m/s, and only when it is one", arguments: [
        (90, 3), (90, nil), (nil, 10), (-1, 10), (.nan, 10), (90, -1), (90, .nan),
    ] as [(Double?, Double?)])
    func courseThatDoesNotCount(course: Double?, speed: Double?) {
        let fix = fix(course: course, speed: speed)
        #expect(MatchModel.course(of: fix) == nil)
        #expect(MatchModel.roadCost(distance: 0, heading: 270, fix: fix) == 0)
        #expect(MatchModel.offRoadCost(fix) < MatchModel.offRoadCost(self.fix(course: 90, speed: 3.1)))
    }

    @Test("being on no known road wins over a road two accuracies away, and loses to one under the wheels",
          arguments: [nil, 0.0] as [Double?])
    func offRoad(course: Double?) {
        for accuracy in [5.0, 10] {
            let fix = fix(accuracy: accuracy, course: course, speed: 10)
            let off = MatchModel.offRoadCost(fix)
            #expect(MatchModel.roadCost(distance: 0, heading: 0, fix: fix) < off)
            #expect(MatchModel.roadCost(distance: 2.2 * accuracy, heading: 0, fix: fix) > off)
        }
    }

    @Test("a fix is too coarse where twice its accuracy goes beyond the furthest reach")
    func tooCoarse() {
        for accuracy in [0.0, 5, 50] {
            #expect(!MatchModel.isTooCoarse(fix(accuracy: accuracy)))
            #expect(MatchModel.reach(accuracy: accuracy) >= 2 * accuracy)
        }
        for accuracy in [50.1, 1_000, .infinity] {
            #expect(MatchModel.isTooCoarse(fix(accuracy: accuracy)))
            #expect(MatchModel.reach(accuracy: accuracy) < 2 * accuracy)
        }
    }

    @Test func theVaguestUsableFixSpeaksForNoRoad() {
        let vague = fix(accuracy: MatchModel.coarsestAccuracy)
        #expect(MatchModel.roadCost(distance: 0, heading: 0, fix: vague) >= MatchModel.offRoadCost(vague))
    }

    @Test func aStepCostsWhatTheWayAndTheStraightLineDifferBy() {
        #expect(MatchModel.stepCost(route: 20, straight: 20, deviation: 5) == 0)
        let longer = MatchModel.stepCost(route: 40, straight: 20, deviation: 5)
        #expect(longer > 0)
        #expect(MatchModel.stepCost(route: 0, straight: 20, deviation: 5) == longer)
        #expect(MatchModel.stepCost(route: 40, straight: 20, deviation: 10) == longer / 2)
    }

    @Test func theLongestRouteIsWhereLeavingTheRoadsCostsAsMuch() {
        let longest = MatchModel.longestRoute(straight: 20, deviation: 5)
        #expect(abs(MatchModel.stepCost(route: longest, straight: 20, deviation: 5)
                    - MatchModel.leaving - MatchModel.joining) < 1e-9)
        #expect(MatchModel.longestRoute(straight: 3_000, deviation: 5) == MatchModel.maximumRoute)
    }

    @Test func totalsAddLikelihoods() {
        #expect(MatchModel.total([]) == .infinity)
        #expect(MatchModel.total([.infinity]) == .infinity)
        #expect(MatchModel.total([2]) == 2)
        #expect(abs(MatchModel.total([2, 2]) - (2 - log(2))) < 1e-12)
        #expect(abs(MatchModel.total([1_000, 2_000]) - 1_000) < 1e-12)
        #expect(MatchModel.total([1, .infinity]) == 1)
    }
}
