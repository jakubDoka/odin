package diff

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:unicode/utf8"

USAGE ::
	"Usage: diff <package-or-file> [-target:<target>] [-oracle:<executable>] [-port:<executable>]\n" +
	"            [-file] [-no-entry-point] [-export-semantics-for:<path> ...] [-expect-rejection]"

main :: proc() {
	context.allocator = context.temp_allocator
	os.exit(run(os.args[1:]))
}

run :: proc(args: []string) -> int {
	if len(args) == 1 && (args[0] == "-h" || args[0] == "--help") {
		fmt.println(USAGE)
		fmt.println(
			"Defaults: target linux_amd64, oracle odin, port same as oracle.",
		)
		fmt.println(
			"By default both compilers must accept. -expect-rejection requires both to exit 1 with diagnostics.",
		)
		fmt.println(
			"Exit status: 0 match, 1 difference, 2 runner or compiler failure.",
		)
		return 0
	}

	if len(args) == 0 || args[0] == "" || strings.starts_with(args[0], "-") {
		fmt.fprintln(os.stderr, USAGE)
		return 2
	}

	pkg := args[0]
	oracle, port, target: string
	expect_rejection := false
	extra_flags := make([dynamic]string)
	for arg in args[1:] {
		switch arg {
		case "-file", "-no-entry-point":
			if !slice.contains(extra_flags[:], arg) {
				append(&extra_flags, arg)
				continue
			}
		case "-expect-rejection":
			if !expect_rejection {
				expect_rejection = true
				continue
			}
		}

		name, _, value := strings.partition(arg, ":")
		setting: ^string
		switch name {
		case "-oracle":
			setting = &oracle
		case "-port":
			setting = &port
		case "-target":
			setting = &target
		case "-export-semantics-for":
			if value != "" {
				append(&extra_flags, arg)
				continue
			}
		}
		if value == "" || setting == nil || setting^ != "" {
			fmt.fprintf(os.stderr, "Invalid or repeated option: %s\n", arg)
			fmt.fprintln(os.stderr, USAGE)
			return 2
		}
		setting^ = value
	}
	if oracle == "" {oracle = "odin"}
	if port == "" {port = oracle}
	if target == "" {target = "linux_amd64"}

	scratch, err := os.make_directory_temp(
		"",
		"odinc2-diff-*",
		context.allocator,
	)
	if err != nil {
		fmt.fprintf(os.stderr, "Could not create export directory: %v\n", err)
		return 2
	}
	defer {
		if cleanup_err := os.remove_all(scratch); cleanup_err != nil {
			fmt.fprintf(os.stderr, "Could not remove %s: %v\n", scratch, cleanup_err)
		}
	}

	oracle_export := fmt.aprintf(
		"%s%soracle.json",
		scratch,
		os.Path_Separator_String,
	)
	port_export := fmt.aprintf(
		"%s%sport.json",
		scratch,
		os.Path_Separator_String,
	)
	reference := check(oracle, pkg, target, oracle_export, extra_flags[:])
	candidate := check(port, pkg, target, port_export, extra_flags[:])
	show_stderr(reference.stderr, candidate.stderr)

	results := [2]Check_Result{reference, candidate}
	names := [2]string{"oracle", "port"}
	for result, i in results {
		name := names[i]
		if result.err != nil {
			fmt.fprintf(os.stderr, "Could not run %s: %v\n", name, result.err)
			return 2
		}
		if !result.state.exited || result.state.signal != 0 {
			fmt.fprintf(
				os.stderr,
				"%s terminated abnormally (exit %d, signal %d)\n",
				name,
				result.state.exit_code,
				result.state.signal,
			)
			return 2
		}
		if result.state.exit_code != 0 && result.state.exit_code != 1 {
			fmt.fprintf(
				os.stderr,
				"%s failed without a compiler rejection (exit %d)\n",
				name,
				result.state.exit_code,
			)
			return 2
		}
	}

	oracle_ok := reference.state.exit_code == 0
	port_ok := candidate.state.exit_code == 0
	if oracle_ok != port_ok {
		fmt.printf(
			"Acceptance differs for %s (%s): oracle exit %d, port exit %d\n",
			pkg,
			target,
			reference.state.exit_code,
			candidate.state.exit_code,
		)
		return 1
	}
	if oracle_ok == expect_rejection {
		observed := "accepted" if oracle_ok else "rejected"
		expected := "rejection" if expect_rejection else "acceptance"
		fmt.printf(
			"Both compilers %s %s (%s); expected %s\n",
			observed,
			pkg,
			target,
			expected,
		)
		return 1
	}
	if expect_rejection {
		for result, i in results {
			if strings.trim_space(result.stderr) == "" {
				fmt.printf("%s rejected %s without a diagnostic\n", names[i], pkg)
				return 1
			}
		}
		fmt.printf("Both compilers rejected %s (%s)\n", pkg, target)
		return 0
	}

	expected := read_export(oracle_export, "Oracle")
	actual := read_export(port_export, "Port")
	if len(expected) == 0 || len(actual) == 0 {
		return 2
	}

	return compare(pkg, target, expected, actual)
}

Check_Result :: struct {
	state:  os.Process_State,
	stderr: string,
	err:    os.Error,
}

check :: proc(
	executable, pkg, target, export_path: string,
	extra_flags: []string,
) -> Check_Result {
	command := make([dynamic]string)
	append(
		&command,
		executable,
		"check",
		pkg,
		"-no-escape-analysis",
		"-no-atomic-analysis",
		"-max-error-count:10000",
		fmt.aprintf("-target:%s", target),
		"-export-semantics:json",
		fmt.aprintf("-export-semantics-file:%s", export_path),
	)
	append(&command, ..extra_flags)

	state, _, stderr, err := os.process_exec(
		{command = command[:]},
		context.allocator,
	)
	return {state, string(stderr), err}
}

show_stderr :: proc(oracle, port: string) {
	left := stderr_lines(oracle)
	right := stderr_lines(port)
	width := len("Oracle stderr")
	for line in left {
		width = max(width, utf8.rune_count_in_string(line))
	}

	fmt.fprintf(os.stderr, "%-*s | Port stderr\n", width, "Oracle stderr")
	for i in 0 ..< max(len(left), len(right)) {
		oracle_line := left[i] if i < len(left) else ""
		port_line := right[i] if i < len(right) else ""
		fmt.fprintf(os.stderr, "%-*s | %s\n", width, oracle_line, port_line)
	}
}

stderr_lines :: proc(output: string) -> []string {
	output := output if output != "" else "(empty)"
	lines := strings.split_lines(strings.trim_suffix(output, "\n"))
	for &line in lines {
		line, _ = strings.replace_all(line, "\t", "    ")
	}
	return lines
}

read_export :: proc(path, name: string) -> []byte {
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil {
		fmt.fprintf(
			os.stderr,
			"%s succeeded but its export could not be read: %v\n",
			name,
			err,
		)
		return nil
	}
	if len(data) == 0 {
		fmt.fprintf(os.stderr, "%s succeeded but its export was empty\n", name)
	}
	return data
}

compare :: proc(pkg, target: string, expected, actual: []byte) -> int {
	offset, line, column := 0, 1, 1
	for offset < min(len(expected), len(actual)) &&
	    expected[offset] == actual[offset] {
		if expected[offset] == '\n' {
			line += 1
			column = 1
		} else {
			column += 1
		}
		offset += 1
	}

	if offset == len(expected) && offset == len(actual) {
		fmt.printf(
			"Identical semantics for %s (%s): %d bytes\n",
			pkg,
			target,
			offset,
		)
		return 0
	}

	fmt.printf("Semantics differ for %s (%s)\n", pkg, target)
	fmt.printf(
		"First difference at byte offset %d (line %d, byte column %d): oracle %s, port %s\n",
		offset,
		line,
		column,
		describe_byte(expected, offset),
		describe_byte(actual, offset),
	)
	fmt.printf(
		"Export sizes: oracle %d bytes, port %d bytes\n",
		len(expected),
		len(actual),
	)
	return 1
}

describe_byte :: proc(data: []byte, offset: int) -> string {
	if offset == len(data) {
		return "EOF"
	}
	return fmt.aprintf("0x%02x", data[offset])
}
