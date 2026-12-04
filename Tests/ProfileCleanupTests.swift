import Foundation
import Testing

@Suite struct ProfileCleanupTests {
    @Test func dropsUnusedDuplicatesFromEarlierInstalls() {
        let personal = Profile(name: "Personal", tint: .purple)
        let work = Profile(name: "Work", tint: .blue)
        let oldPersonal = Profile(name: "Personal", tint: .purple)
        let oldWork = Profile(name: "Work", tint: .blue)
        let olderWork = Profile(name: "work", tint: .blue)
        let spaces = [
            Space(name: "Personal", profileID: personal.id),
            Space(name: "Work", profileID: work.id),
        ]
        let drop = Profile.leftoverDuplicates([oldPersonal, personal, oldWork, work, olderWork], spaces: spaces)
        #expect(drop == [oldPersonal.id, oldWork.id, olderWork.id])
    }

    @Test func keepsUnusedProfilesWithTheirOwnName() {
        let personal = Profile(name: "Personal", tint: .purple)
        let side = Profile(name: "Side Project", tint: .green)
        let spaces = [Space(name: "Personal", profileID: personal.id)]
        #expect(Profile.leftoverDuplicates([personal, side], spaces: spaces).isEmpty)
    }

    @Test func keepsOneOfDuplicatesNoSpaceUses() {
        let a = Profile(name: "Work", tint: .blue)
        let b = Profile(name: "Work", tint: .blue)
        let home = Profile(name: "Home", tint: .purple)
        let drop = Profile.leftoverDuplicates([a, b, home], spaces: [Space(name: "Home", profileID: home.id)])
        #expect(drop == [b.id])
    }
}
