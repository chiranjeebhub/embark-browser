import Foundation
import Testing

struct MoveAcrossSpacesTests {
    private func tab(_ title: String, folder: Folder.ID? = nil) -> BrowserTab {
        var tab = BrowserTab(title: title, url: URL(string: "https://\(title).com")!)
        tab.folderID = folder
        return tab
    }

    @Test func movesFolderWithSubfoldersTabsAndNotes() {
        let top = Folder(name: "Work"), sub = Folder(name: "Docs", parentID: top.id)
        var note = BrowserTab.newNote()
        note.folderID = sub.id
        let a = tab("a", folder: top.id), b = tab("b", folder: sub.id), loose = tab("loose")

        var from = Space(name: "From", profileID: UUID())
        from.folders = [top, sub]
        from.tabs = [a, loose, b, note]
        from.selectedTabID = b.id
        from.splits = [Split(tabIDs: [a.id, loose.id])]
        var to = Space(name: "To", profileID: UUID())
        to.tabs = [tab("x")]

        let moved = SpaceOutline.movingFolder([from, to], sub.id, to: to.id)
        let newFrom = moved[0], newTo = moved[1]
        #expect(newFrom.allFolders.map(\.id) == [top.id])
        #expect(newFrom.tabs.map(\.id) == [a.id, loose.id])
        #expect(newFrom.selectedTabID == a.id)
        #expect(newFrom.splits?.count == 1)
        #expect(newTo.allFolders.map(\.id) == [sub.id])
        #expect(newTo.folder(sub.id)?.parentID == nil)
        #expect(newTo.tabs.map(\.id).suffix(2) == [b.id, note.id])
        #expect(newTo.tabs.first { $0.id == note.id }?.isNote == true)

        let whole = SpaceOutline.movingFolder([from, to], top.id, to: to.id)
        #expect(Set(whole[1].allFolders.map(\.id)) == [top.id, sub.id])
        #expect(whole[1].folder(sub.id)?.parentID == top.id)
        #expect(whole[0].tabs.map(\.id) == [loose.id])
        #expect(whole[0].splits?.isEmpty ?? true)
    }

    @Test func movingToTheSameSpaceChangesNothing() {
        let folder = Folder(name: "F")
        var space = Space(name: "S", profileID: UUID())
        space.folders = [folder]
        space.tabs = [tab("a", folder: folder.id)]
        #expect(SpaceOutline.movingFolder([space], folder.id, to: space.id) == [space])
    }
}
