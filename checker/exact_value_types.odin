package checker

ExactValueKind :: enum i32 {
	ExactValue_Invalid = 0,
	ExactValue_Bool = 1,
	ExactValue_String = 2,
	ExactValue_Integer = 3,
	ExactValue_Float = 4,
	ExactValue_Complex = 5,
	ExactValue_Quaternion = 6,
	ExactValue_Pointer = 7,
	ExactValue_Compound = 8,
	ExactValue_Procedure = 9,
	ExactValue_Typeid = 10,
	ExactValue_String16 = 11,
	ExactValue_AsmTemplate = 12,
	ExactValue_Variant = 13,
	ExactValue_Rational = 14, // exact num/den for untyped float constants
	ExactValue_Count,
}

ExactValue_Invalid :: ExactValueKind.ExactValue_Invalid
ExactValue_Bool :: ExactValueKind.ExactValue_Bool
ExactValue_String :: ExactValueKind.ExactValue_String
ExactValue_Integer :: ExactValueKind.ExactValue_Integer
ExactValue_Float :: ExactValueKind.ExactValue_Float
ExactValue_Complex :: ExactValueKind.ExactValue_Complex
ExactValue_Quaternion :: ExactValueKind.ExactValue_Quaternion
ExactValue_Pointer :: ExactValueKind.ExactValue_Pointer
ExactValue_Compound :: ExactValueKind.ExactValue_Compound
ExactValue_Procedure :: ExactValueKind.ExactValue_Procedure
ExactValue_Typeid :: ExactValueKind.ExactValue_Typeid
ExactValue_String16 :: ExactValueKind.ExactValue_String16
ExactValue_AsmTemplate :: ExactValueKind.ExactValue_AsmTemplate
ExactValue_Variant :: ExactValueKind.ExactValue_Variant
ExactValue_Rational :: ExactValueKind.ExactValue_Rational
ExactValue_Count :: ExactValueKind.ExactValue_Count

ExactValue :: struct {
	kind:         ExactValueKind,
	using _:      struct #raw_union {
		value_bool:         bool,
		value_string:       string,
		value_integer:      BigInt,
		value_float:        f64,
		value_rational:     ^BigRat,
		value_pointer:      i64, // NOTE(bill): This must be an integer and not a pointer
		value_complex:      ^ExactComplex,
		value_quaternion:   ^ExactQuaternion,
		value_compound:     ^Ast,
		value_procedure:    ^Ast,
		value_typeid:       ^Type,
		value_string16:     String16,
		value_asm_template: ^Ast,
		value_variant:      ^Ast,
	},
	variant_type: ^Type,
}

// Complex/quaternion components are exact numeric values (Integer/Rational/Float), so their constant
// arithmetic keeps full precision until the value is rounded to a concrete type.
ExactComplex :: struct {
	real: ExactValue,
	imag: ExactValue,
}

ExactQuaternion :: struct {
	imag: ExactValue,
	jmag: ExactValue,
	kmag: ExactValue,
	real: ExactValue,
}
