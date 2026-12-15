package checker

VettedEntityKind :: enum i32 {
	VettedEntity_Invalid,
	VettedEntity_Unused,
	VettedEntity_Shadowed,
	VettedEntity_Shadowed_And_Unused,
}

VettedEntity_Invalid :: VettedEntityKind.VettedEntity_Invalid
VettedEntity_Unused :: VettedEntityKind.VettedEntity_Unused
VettedEntity_Shadowed :: VettedEntityKind.VettedEntity_Shadowed
VettedEntity_Shadowed_And_Unused ::
	VettedEntityKind.VettedEntity_Shadowed_And_Unused

VettedEntity :: struct {
	kind:   VettedEntityKind,
	entity: ^Entity,
	other:  ^Entity,
}

GlobalEnumValue :: struct {
	name:  cstring,
	value: i64,
}

CollectEntityWorkerData :: struct {
	c:       ^Checker,
	ctx:     CheckerContext,
	untyped: UntypedExprInfoMap,
}

TypeAndValueMutexStripes_COUNT :: 128

GlobalInitOrderData :: struct {
	info:      ^CheckerInfo,
	dep_graph: [dynamic]^EntityGraphNode,
}

EntityGraphEdgesWork :: struct {
	vars:       ^PtrMap(^Entity, ^EntityGraphNode),
	nodes:      []^EntityGraphNode,
	next:       int,
	tasks_left: int, // NOTE(bill): the last to finish starts the initialization order
	group:      ^TaskGroup,
	init_order: ^GlobalInitOrderData,
}

EntityGraphVariablesChunk :: struct {
	entities:  []^Entity,
	variables: [dynamic]^Entity,
}

EntityGraph :: struct {
	vars:       PtrMap(^Entity, ^EntityGraphNode),
	nodes:      [dynamic]^EntityGraphNode,
	edges_work: EntityGraphEdgesWork,
	init_order: GlobalInitOrderData,
	tasks:      TaskGroup, // the edge searches, then the initialization order
}

ImportPathItem :: struct {
	pkg:  ^AstPackage,
	decl: ^Ast,
}

CheckProcedureBodyWorkerData :: struct {
	c:       ^Checker,
	untyped: UntypedExprInfoMap,
}

TypeAndValueMutexStripes :: struct #align (GB_CACHE_LINE_SIZE) {
	mutex:   BlockingMutex,
	padding: [GB_CACHE_LINE_SIZE - size_of(BlockingMutex)]u8,
}
