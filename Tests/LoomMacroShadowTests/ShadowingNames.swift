// Types of this module named like the library types the generated code uses. The expansions
// write every library name with its module (`Loom.`, `LoomCore.`; `01-models-and-macros.md`
// §6.8 rule 3), so none of these is ever picked up by generated code.

struct UUID {}
struct Record {}
struct TableRecord {}
struct ViewRecord {}
struct Identified {}
struct IdentifiedTableRecord {}
struct EntityIdentifier {}
struct EntityID {}
struct Live {}
struct Database {}
struct StatementHandle {}
struct ManagedIndex {}
struct ManagedBinder {}
struct ColumnExpression {}
struct ColumnNamespace {}
struct Expression {}
struct Field {}
struct DraftProtocol {}
struct PatchProtocol {}
struct TableSchema {}
struct ColumnSchema {}
struct ForeignKeySchema {}
struct IndexSchema {}
struct ForeignKeyDescriptor {}
struct RelationshipLoader {}
struct ViewDefinition {}
struct JSON {}
struct TextDate {}
struct LoomError {}

@globalActor
actor DatabaseActor {
  static let shared = DatabaseActor()
}
struct Repository {}
struct IdentifiedRepository {}
struct WritableRepository {}
struct WritableIdentifiedRepository {}
struct ObservableRepository {}
