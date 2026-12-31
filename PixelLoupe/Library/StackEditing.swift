import CoreData
import Foundation

/// Stacking commands (Photo ▸ Stacking), each one undoable step.
extension PhotoEditing {
    /// Groups the photos into one stack, top photo first (as given). Photos already in a stack leave
    /// it. Needs at least two photos. Returns whether a stack was made.
    @discardableResult
    func groupIntoStack(_ ids: [NSManagedObjectID]) -> Bool {
        let members = photos(ids)
        guard members.count >= 2 else { return false }
        let context = store.viewContext
        for photo in members { PhotoStack.remove(photo, in: context) }
        let stack = PhotoStack(context: context)
        stack.isCollapsed = true
        for photo in members { photo.stack = stack }
        stack.renumber(members)
        commit(String(localized: "Group into Stack"))
        return true
    }

    /// Dissolves the stacks the photos belong to.
    func unstack(_ ids: [NSManagedObjectID]) {
        let stacks = Set(photos(ids).compactMap(\.stack))
        guard !stacks.isEmpty else { return }
        for stack in stacks { dissolve(stack) }
        commit(stacks.count == 1 ? String(localized: "Unstack") : String(localized: "Unstack Photos"))
    }

    /// Collapses stacks that are open and opens those that are closed.
    func toggleCollapsed(_ ids: [NSManagedObjectID]) {
        let stacks = Set(photos(ids).compactMap(\.stack))
        guard !stacks.isEmpty else { return }
        for stack in stacks {
            stack.isCollapsed.toggle()
            stack.refreshHidden()
        }
        commit(stacks.allSatisfy(\.isCollapsed) ? String(localized: "Collapse Stack") : String(localized: "Expand Stack"))
    }

    func setAllStacksCollapsed(_ collapsed: Bool) {
        let all = (try? store.viewContext.fetch(PhotoStack.fetchRequest())) ?? []
        let changing = all.filter { $0.isCollapsed != collapsed }
        guard !changing.isEmpty else { return }
        for stack in changing {
            stack.isCollapsed = collapsed
            stack.refreshHidden()
        }
        commit(collapsed ? String(localized: "Collapse All Stacks") : String(localized: "Expand All Stacks"))
    }

    /// Makes the photo the top of its stack.
    func moveToTopOfStack(_ id: NSManagedObjectID) {
        guard let photo = photos([id]).first, let stack = photo.stack, photo.stackPosition != 1 else { return }
        stack.renumber([photo] + stack.orderedPhotos.filter { $0 !== photo })
        commit(String(localized: "Move to Top of Stack"))
    }

    /// Takes the photos out of their stacks (a stack left with one photo dissolves).
    func removeFromStack(_ ids: [NSManagedObjectID]) {
        let members = photos(ids).filter { $0.stack != nil }
        guard !members.isEmpty else { return }
        for photo in members { PhotoStack.remove(photo, in: store.viewContext) }
        commit(String(localized: "Remove from Stack"))
    }

    /// The photos Split Stack would move to a new stack, in stack order: with one photo selected, it and those
    /// below it; with several, the ones selected. Empty unless they're part (not all) of one open stack.
    func splittable(_ ids: [NSManagedObjectID]) -> [Photo] {
        let selected = photos(ids)
        guard let stack = selected.first?.stack, !stack.isCollapsed, selected.allSatisfy({ $0.stack === stack }) else { return [] }
        let ordered = stack.orderedPhotos
        let moving = selected.count == 1
            ? Array(ordered.drop { $0 !== selected[0] })
            : ordered.filter(selected.contains)
        return moving.count < ordered.count ? moving : []
    }

    /// Splits the stack in two. A side left with one photo is no longer stacked.
    func splitStack(_ ids: [NSManagedObjectID]) {
        let moving = splittable(ids)
        guard !moving.isEmpty else { return }
        for photo in moving { PhotoStack.remove(photo, in: store.viewContext) }
        if moving.count > 1 {
            let stack = PhotoStack(context: store.viewContext)
            stack.isCollapsed = false
            for photo in moving { photo.stack = stack }
            stack.renumber(moving)
        }
        commit(String(localized: "Split Stack"))
    }

    /// Whether the photo can move `offset` places (-1 is up) within its stack.
    func canMoveInStack(_ id: NSManagedObjectID, by offset: Int) -> Bool {
        guard let photo = photos([id]).first, let ordered = photo.stack?.orderedPhotos,
              let index = ordered.firstIndex(of: photo) else { return false }
        return ordered.indices.contains(index + offset)
    }

    func moveInStack(_ id: NSManagedObjectID, by offset: Int) {
        guard canMoveInStack(id, by: offset), let photo = photos([id]).first, let stack = photo.stack else { return }
        var ordered = stack.orderedPhotos
        guard let index = ordered.firstIndex(of: photo) else { return }
        ordered.swapAt(index, index + offset)
        stack.renumber(ordered)
        commit(offset < 0 ? String(localized: "Move Up in Stack") : String(localized: "Move Down in Stack"))
    }

    private func dissolve(_ stack: PhotoStack) {
        for photo in stack.photos {
            photo.stack = nil
            photo.stackPosition = 0
            photo.isHiddenInStack = false
        }
        store.viewContext.delete(stack)
    }

    private func commit(_ actionName: String) {
        store.viewContext.processPendingChanges()
        store.viewContext.undoManager?.setActionName(actionName)
        store.save()
    }
}
