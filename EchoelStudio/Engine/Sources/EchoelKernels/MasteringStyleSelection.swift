import EchoelCore

extension MasteringStyle {
    /// Reuse the chosen mastering insert or append one to the existing chain in a single edit.
    @MainActor
    public func apply(in store: ProjectStore, insert: InsertID? = nil) throws -> InsertID {
        guard let state else { throw CommandError.invalidValue(parameter: "style", reason: "cannot encode settings") }
        var commands: [Command] = []
        let id: InsertID
        if let insert {
            guard store.project.masterInserts.contains(where: {
                $0.id == insert && StandardEffect(component: $0.plugin) == .deepmaster
            }) else { throw CommandError.invalidValue(parameter: "insert", reason: "requires the mastering effect") }
            id = insert
        } else {
            id = InsertID()
            commands.append(.addMasterInsert(id: id, plugin: StandardEffect.deepmaster.component, index: nil))
        }
        commands.append(.setMasterInsertState(id, state))
        try store.perform(commands, title: "Mastering Style · " + rawValue)
        return id
    }
}
