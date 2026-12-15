package checker

ProcUsingVar :: struct {
	e:    ^Entity,
	uvar: ^Entity,
}

TypeCheckSig :: proc(t: ^Type) -> bool
