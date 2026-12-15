package checker

// Global declarations: 'when's and 'foreign' blocks resolved on demand in `check_import_entities`, then the
// global entities checked in groups of a dependency graph, plus what `-internal-global-entity-graph` reports

// Timing for -internal-global-entity-graph: the self time of each global entity, and the parts of
// `check_import_entities`

GlobalEntityTime :: struct {
	ticks:          u64,
	in_global_loop: bool,
}

GlobalImportStagePart :: enum i32 {
	GlobalImportStage_Imports,
	GlobalImportStage_Placeholders,
	GlobalImportStage_DeclSources,
	GlobalImportStage_TypeAliases,
	GlobalImportStage_COUNT,
}

GlobalImportStage_Imports :: GlobalImportStagePart.GlobalImportStage_Imports
GlobalImportStage_Placeholders ::
	GlobalImportStagePart.GlobalImportStage_Placeholders
GlobalImportStage_DeclSources ::
	GlobalImportStagePart.GlobalImportStage_DeclSources
GlobalImportStage_TypeAliases ::
	GlobalImportStagePart.GlobalImportStage_TypeAliases
GlobalImportStage_COUNT :: GlobalImportStagePart.GlobalImportStage_COUNT

GlobalDeclSourceName :: struct {
	name:    InternedString,
	scope:   ^Scope,
	decl:    ^Ast, // ValueDecl or ForeignImportDecl
	in_else: bool, // within the else branch of a 'when'
}

GlobalDeclSource :: struct {
	node:               ^Ast, // WhenStmt or ForeignBlockDecl
	file:               ^AstFile,
	parent:             ^GlobalDeclSource,
	in_else:            bool,
	reachable:          bool,
	reported_cycle:     bool,
	state:              EntityState,
	foreign_context:    ForeignContext,
	names:              [dynamic]GlobalDeclSourceName,
	cycle:              ^GlobalWhenCycle,
	cycle_index:        i32,
	predetermined:      bool,
	predetermined_cond: bool,
}

// A possible cycle between global 'when's, found from syntax; the branches are chosen by trying every
// combination, see `search_global_when_cycle`
GlobalWhenCycle :: struct {
	sources:  [dynamic]^GlobalDeclSource, // in source order
	decls:    PtrSet(^Ast), // declarations in the cycle, whose checking depends on the choice
	searched: bool,
}

// One condition evaluated for one choice of branches: lookups see the declarations of the chosen
// branches, and scratch copies of the declarations in `cycle->decls`
GlobalWhenTrial :: struct {
	cycle:         ^GlobalWhenCycle,
	mask:          u32, // bit i: `cycle->sources[i]` takes its first branch
	reachable:     u32,
	used:          u32, // sources whose chosen branch a lookup found
	real_depth:    int, // within the check of an entity outside the trial
	unsupported:   bool,
	broken:        bool, // that entity reached the cycle, which the graph missed
	decl_entities: PtrMap(^Ast, ^[dynamic]^Entity),
	scratch:       PtrSet(^Entity),
}

GlobalDeclSourceFrame :: struct {
	source: ^GlobalDeclSource,
	needs:  InternedString, // the placeholder being resolved for it
}

PlaceholderScope_File :: 1 << 0
PlaceholderScope_Pkg :: 1 << 1

GlobalDeclScan :: struct {
	sources:            [dynamic]^GlobalDeclSource,
	placeholder_scopes: [dynamic]^Scope,
}

GlobalDeclScanTask :: struct {
	scan: ^GlobalDeclScan,
	pkg:  ^AstPackage,
}

GlobalGroup :: struct {
	start: i32, // into `GlobalGroupGraph::members`
	count: i32,
	done:  bool,
}

GlobalGroupGraph :: struct {
	nodes:             [dynamic]^Entity, // a node's index is kept on its entity, see `Entity::global_graph_node`
	offsets:           [dynamic]i32, // node -> the nodes it names, as `targets[offsets[v]..<offsets[v+1]]`
	targets:           [dynamic]i32,
	group_of:          [dynamic]i32,
	groups:            [dynamic]GlobalGroup, // every dependency of a group has a lower index
	members:           [dynamic]i32, // nodes by group in source order
	dependent_offsets: [dynamic]i32, // group -> the groups that depend on it as `dependents[dependent_offsets[gi]..<dependent_offsets[gi+1]]`
	dependents:        [dynamic]i32,
	pending:           [^]i32, // per group its dependencies not yet done
	checker:           ^Checker,
	active:            bool,
	missing_edges:     int,
}

GlobalPlaceholderHit :: struct {
	scope: ^Scope,
	name:  InternedString,
}

GlobalGraphWalk :: struct {
	scope: ^Scope,
	refs:  ^[dynamic]^Entity,
	hits:  ^[dynamic]GlobalPlaceholderHit, // set: before any 'when' is resolved, a lookup passing a placeholder records it
}

GlobalGraphWalkNode :: struct {
	task:          i32,
	targets_lo:    i32,
	target_count:  i32,
	refs_lo:       i32,
	ref_count:     i32,
	first_of_decl: i32, // set after the walk
	shares_decl:   bool, // with the node before it
}

GlobalGraphWalkTask :: struct {
	g:          ^GlobalGroupGraph,
	walked:     [^]GlobalGraphWalkNode,
	next:       ^i32,
	node_count: i32,
	index:      i32,
	targets:    [dynamic]i32,
	refs:       [dynamic]^Entity, // lazy entities which were not nodes
	ref_nodes:  [dynamic]i32, // the node each became after the walk, or -1
}

GlobalGraphFillChunk :: struct {
	g:             ^GlobalGroupGraph,
	walked:        [^]GlobalGraphWalkNode,
	tasks:         [^]GlobalGraphWalkTask,
	lo:            i32,
	hi:            i32,
	initial_count: i32,
}

GlobalGraphNodesChunk :: struct {
	g:        ^GlobalGroupGraph,
	entities: []^Entity,
	nodes:    [dynamic]^Entity,
	first:    i32,
}

GlobalWhenNodeKind :: enum u8 {
	GlobalWhenNode_Source,
	GlobalWhenNode_Decl,
	GlobalWhenNode_Entity,
}

GlobalWhenNode_Source :: GlobalWhenNodeKind.GlobalWhenNode_Source
GlobalWhenNode_Decl :: GlobalWhenNodeKind.GlobalWhenNode_Decl
GlobalWhenNode_Entity :: GlobalWhenNodeKind.GlobalWhenNode_Entity

GlobalWhenNode :: struct {
	kind:   GlobalWhenNodeKind,
	source: ^GlobalDeclSource, // of a source or a declaration
	decl:   ^Ast,
	entity: ^Entity,
}

GlobalWhenFailureKind :: enum u8 {
	GlobalWhenFailure_None,
	GlobalWhenFailure_Invalid, // Cannot be evaluated
	GlobalWhenFailure_Disagrees, // Picks the other branch
	GlobalWhenFailure_OwnBranch, // A chosen branch is needed to decide its own condition
}

GlobalWhenFailure_None :: GlobalWhenFailureKind.GlobalWhenFailure_None
GlobalWhenFailure_Invalid :: GlobalWhenFailureKind.GlobalWhenFailure_Invalid
GlobalWhenFailure_Disagrees ::
	GlobalWhenFailureKind.GlobalWhenFailure_Disagrees
GlobalWhenFailure_OwnBranch ::
	GlobalWhenFailureKind.GlobalWhenFailure_OwnBranch

GlobalWhenTrialResult :: struct {
	failure:     GlobalWhenFailureKind,
	source:      i32,
	value:       bool,
	unsupported: bool,
	broken:      bool,
}

GlobalGraphSortItem :: struct {
	key: u64,
	id:  i32,
}
