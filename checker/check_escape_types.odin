package checker

EscapeStepKind :: enum u8 {
	EscapeStep_Invalid,
	EscapeStep_Field,
	EscapeStep_AnyElement,
	EscapeStep_Deref, // into what the pointer at the path so far points to
}

EscapeStep_Invalid :: EscapeStepKind.EscapeStep_Invalid
EscapeStep_Field :: EscapeStepKind.EscapeStep_Field
EscapeStep_AnyElement :: EscapeStepKind.EscapeStep_AnyElement
EscapeStep_Deref :: EscapeStepKind.EscapeStep_Deref

EscapeStep :: struct {
	kind:  EscapeStepKind,
	field: ^Entity,
}

EscapeObject :: struct {
	entity: ^Entity,
	temp:   ^Ast,
}

EscapeOriginKind :: enum u8 {
	EscapeOrigin_Invalid,
	EscapeOrigin_Outer, // e.g. a global, named by `obj` and `path` when known
	EscapeOrigin_Local,
	EscapeOrigin_Temp,
	EscapeOrigin_Owned, // the buffer of a local dynamic array or map, tracked as its contents
	EscapeOrigin_Variadic,
	EscapeOrigin_Param, // what the pointers a parameter holds at its path point to, which is the caller's
	EscapeOrigin_ParamLoad, // what the pointers loaded once through them point to
	EscapeOrigin_ParamDeep, // what is reached by loading through them more than once
}

EscapeOrigin_Invalid :: EscapeOriginKind.EscapeOrigin_Invalid
EscapeOrigin_Outer :: EscapeOriginKind.EscapeOrigin_Outer
EscapeOrigin_Local :: EscapeOriginKind.EscapeOrigin_Local
EscapeOrigin_Temp :: EscapeOriginKind.EscapeOrigin_Temp
EscapeOrigin_Owned :: EscapeOriginKind.EscapeOrigin_Owned
EscapeOrigin_Variadic :: EscapeOriginKind.EscapeOrigin_Variadic
EscapeOrigin_Param :: EscapeOriginKind.EscapeOrigin_Param
EscapeOrigin_ParamLoad :: EscapeOriginKind.EscapeOrigin_ParamLoad
EscapeOrigin_ParamDeep :: EscapeOriginKind.EscapeOrigin_ParamDeep

// what of an argument flows, e.g. what it loads through a dynamic array or map is its buffer
EscapeFlowKind :: enum u8 {
	EscapeFlow_Invalid,
	EscapeFlow_Value, // the pointers of the argument, or offsets of them
	EscapeFlow_Load, // the pointers loaded once through them
	EscapeFlow_Write, // of no argument: the callers take what it may write over as cleared
}

EscapeFlow_Invalid :: EscapeFlowKind.EscapeFlow_Invalid
EscapeFlow_Value :: EscapeFlowKind.EscapeFlow_Value
EscapeFlow_Load :: EscapeFlowKind.EscapeFlow_Load
EscapeFlow_Write :: EscapeFlowKind.EscapeFlow_Write

EscapeFlowTargetKind :: enum u8 {
	EscapeFlowTarget_Invalid,
	EscapeFlowTarget_Result,
	EscapeFlowTarget_Pointee, // what an argument points to
	EscapeFlowTarget_Loaded, // what a pointer loaded once through an argument points to
	EscapeFlowTarget_Deep, // what is reached by loading through an argument more than once
	EscapeFlowTarget_Outer, // e.g. a global
}

EscapeFlowTarget_Invalid :: EscapeFlowTargetKind.EscapeFlowTarget_Invalid
EscapeFlowTarget_Result :: EscapeFlowTargetKind.EscapeFlowTarget_Result
EscapeFlowTarget_Pointee :: EscapeFlowTargetKind.EscapeFlowTarget_Pointee
EscapeFlowTarget_Loaded :: EscapeFlowTargetKind.EscapeFlowTarget_Loaded
EscapeFlowTarget_Deep :: EscapeFlowTargetKind.EscapeFlowTarget_Deep
EscapeFlowTarget_Outer :: EscapeFlowTargetKind.EscapeFlowTarget_Outer

// what an argument holds at a path may reach a result of the call, or be stored where it outlives the call
EscapeFlow :: struct {
	kind:         EscapeFlowKind,
	param:        int,
	param_path:   EscapePath,
	target:       EscapeFlowTargetKind,
	target_index: int, // of the result, or of the argument it is stored through
	target_path:  EscapePath, // within the result, or of the pointer within that argument
	value_path:   EscapePath, // within what is stored through a loaded pointer, where the argument's pointers are
	global:       ^Entity, // of an outer target when known: the target and value paths are then within it; for a write, null means any global
}

// immutable once made, so paths share their steps
EscapePath :: []EscapeStep
