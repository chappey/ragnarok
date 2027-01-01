package js

/*
From tokens to a tree: ES2020, 12 to 15. A pattern looks like a literal until what follows is `=` or `=>`, so it is read
as one and then turned into a pattern, which the specification calls a cover grammar.

What a module says about others is in lists beside its tree, and `module_finish` makes what a Module needs of them.
*/

Node_Kind :: enum u8 {
	None,
	// Expressions
	Number, String, // value
	Template, // a: strings and expressions in turn
	Template_Object, // a: String, or undefined, each with an `a` that is the String as it was written
	Regexp, // value: the pattern, b: its flags as a String
	Name, // value
	This, Null, True, False, New_Target, Import_Meta,
	Import_Call, // a: what is asked for, b: options, or nil
	Array, // a: items, also Hole and Spread
	Object, // a: Property, or Spread
	Function, // value: its name, a: parameters, b: statements or an expression, c: the names of its variables
	Class, // value: its name, a: what it extends, b: the constructor, c: Property, d: Class_Private or nil
	Class_Private, // a, b: a Function for each object and one for the class itself, or nil, c: a Name for each private one
	Await, // a
	Yield, Yield_All, // a: or nil
	Unary, // token, a
	Update, // token, a. Prefix: ++a
	Binary, // token, a, b
	Logical, // token, a, b
	Assign, // token, a, b
	Conditional, // a, b, c
	Sequence, // a: expressions
	Member, // a, value: the name
	Index, // a, b
	Super_Member, // value
	Super_Index, // b
	Call, // a, b: arguments
	New, // a, b: arguments
	Super_Call, // b: arguments
	Optional_Chain, // a: a chain that ends early if what is before a ?. in it is nothing
	Spread, // a
	Hole,
	Items, // values: so many items, or Property, that are constants
	Private_Name, // value: of an Index, or in front of `in`
	Property, // a: the key, b: the value. In a class also value: which hidden variable has the key or the private method
	Field, // of the Function of a class. a: the key or nil for a static block, b: the value or nil, value: as above
	// Patterns
	Object_Pattern, // a: Property, whose b is a target, or Rest
	Array_Pattern, // a: targets, also Hole and Rest
	Default, // a: target, b: what it is if there is nothing
	Rest, // a: target
	// Statements
	Declare, // token: Var, Let or Const, a: Declarator
	Declarator, // a: target, b: value or nil
	Expression, // a
	Block, // a: statements
	If, // a, b, c
	For, // a, b, c, d: body
	For_In, For_Of, // a: Declare or a target, b: what goes through, d: body
	While, // a, d: body
	With, // a, d: body
	Do, // a, d: body
	Return, Throw, // a
	Break, Continue, // value: a label, or HOLE
	Try, // a: block, b: parameter or nil, c: block or nil, d: block or nil
	Switch, // a, b: Case
	Case, // a: or nil, b: statements
	Labelled, // value, a
	Empty,
	// In the lists of a module: https://262.ecma-international.org/16.0/#sec-modules
	Module_Request, // value: the text
	Module_Import, // value: the name there, or HOLE for all of it, a: Name, to: which request
	Module_Export, // value: the name, or HOLE for all, a: Name of what it is, or that is HOLE, to: 0 if it is its own, or 1 + which request
}

Node_Flag :: enum u8 {
	Parens,
	Optional, // ?. in front
	Computed,
	Static,
	Getter,
	Setter,
	Method,
	Prefix,
	Statement, // a function or class that is a declaration
	Lone_Expression, // an arrow function without braces
	Short, // {a}
	Closures, // of a For: there are functions in its condition or update
	Hoisted, // a function in a block, or its name: it is a variable of the function around it as well
	Static_Block, // the function of one: there is no `return`
	Awaits, // for await, or a Declare: await using
	Using, // a Declare, whose token is Const then
	Trailing_Comma, // behind a Spread, which cannot be a parameter then
	Tail, // a Call whose result the function returns as it is
	Deferred, // an Import_Call or Module_Request with `defer`
	Source_Phase, // the same with `source`
	Css_Type, // a Module_Request whose `type` is that
	Text_Type,
	Other_Type,
}

Node :: struct {
	kind:       Node_Kind,
	token:      Token,
	flags:      bit_set[Node_Flag; u32],
	traits:     bit_set[Code_Flag; u16], // of a Function
	from:       u32, // where it began in the source
	a, b:       ^Node,
	using _:    struct #raw_union {
		c:      ^Node,
		lazy:   ^Lazy, // of a Function that is one
		values: ^Values, // of Items
	},
	using _:    struct #raw_union {
		d:  ^Node,
		to: uint, // of a Function: where it ended in the source, or 0 if no script has written it. For a module as above
		// Of an Array or Object of nothing but constants: twice how many Values it takes, and 1 if there is any inside that
		// is no Array or Object. A pattern has none of those.
		constant: uint,
	},
	next:       ^Node, // in the same list
	value:      Value,
}

CHUNK_NODES :: 62 // our choice: a piece of 4 KiB

@(private="file")
Chunk :: struct {
	before: ^Chunk,
	nodes:  [CHUNK_NODES]Node,
}

Parser :: struct {
	using lexer: Lexer,
	chunk:       rawptr,
	chunk_used:  int,
	spare:       Node, // stands for any that there is no memory for
	function:    ^Node, // the one that is read
	strict:      bool,
	no_in:       bool, // `in` ends the expression, as in the head of a for
	functions:   int, // so many were read
	cover:       bool, // there was a {a = 1} or a second __proto__, which has to become a pattern
	stops:       int, // how many `yield` and `await` were in this function up to here
	awaits:      int, // how often `await` was a name in this function up to here
	supers:      int, // how many calls of `super` were read
	called_at:   int, // 1 + where a function would begin that is called at once
	compiler:    ^Compiler,
	withs:       int, // so many `with` are around what is read. Those of the host are there from the start
	is_known:    bool, // it was read without a mistake before
	goal:        Goal,
	brace:       int, // where the body of the first function has to begin, or 0
	state:       bit_set[Around_Flag; u8], // In_Function, In_Method and In_Field of what is read
	evals:       Evals,
	again:       bool, // there is a function that has to be in `evals` and was not
	eval_at:     int, // the last direct `eval`
	names:       []Local, // of the text of a direct `eval`: what is around it
	vars:        int, // these are the same as in Lazy
	around:      bit_set[Around_Flag; u8],
	module:      ^Module, // that is read, or nil
	requests:    List,
	imports:     List,
	exports:     List,
}

/*
Where the functions begin that call `eval` directly outside of strict mode. Such a function has an object for the variables
that this can declare, which all functions inside have to know of. But the call can come after them. So a source with one is
read again from its start with what is known then. No other is.
*/
@(private)
Evals :: struct {
	items:           [^]u32, // sorted
	count, capacity: int,
}

@(private="file")
eval_find :: proc "contextless" (p: ^Parser, from: u32) -> (at: int, found: bool) {
	low, high := 0, p.evals.count
	for low < high {
		middle := (low + high) / 2
		if p.evals.items[middle] < from {
			low = middle + 1
		} else {
			high = middle
		}
	}
	return low, low < p.evals.count && p.evals.items[low] == from
}

@(private)
eval_add :: proc "contextless" (p: ^Parser, from: u32) {
	e := &p.evals
	at, found := eval_find(p, from)
	if found {
		return
	}
	if e.count == e.capacity {
		capacity := max(e.capacity * 2, 16)
		items := raw_new(p.vm, u32, capacity)
		if items == nil {
			lexer_fail(p, "")
			return
		}
		copy(items[:e.count], e.items[:e.count])
		raw_free(p.vm, e.items)
		e.items, e.capacity = items, capacity
	}
	if !burn(p.vm, (e.count - at) >> 6) {
		lexer_fail(p, "")
		return
	}
	copy(e.items[at + 1:e.count + 1], e.items[at:e.count]) // Nearly always it is the last.
	e.items[at] = from
	e.count += 1
	p.again = true
}

// After a function or a program was read: whether that has to be done once more. The parser is as it began then.
@(private)
parse_again :: proc "contextless" (p: ^Parser, begun: ^Parser) -> bool {
	if !p.again || p.failed {
		return false
	}
	evals := p.evals
	p.evals = {}
	parser_free(p)
	p^ = begun^
	p.evals = evals
	return true
}

// What the call is in, which its Node has as its value
@(private="file")
eval_note :: proc "contextless" (p: ^Parser, call: ^Node) {
	call.value = int_value(i32(transmute(u8)p.state))
	p.eval_at = int(call.from) + 1
	p.function.traits += {.Has_Eval}
	if .In_Method in p.state { // It may call `super`.
		p.supers += 1
	}
	if !p.strict && .Program not_in p.function.traits && .Eval_Vars not_in p.function.traits {
		eval_add(p, p.function.from)
	}
}

@(private)
node_new :: proc "contextless" (p: ^Parser, kind: Node_Kind) -> ^Node {
	if p.chunk == nil || p.chunk_used == CHUNK_NODES {
		chunk := raw_new(p.vm, Chunk, 1)
		if chunk == nil {
			lexer_fail(p, "")
			// Nobody reads what is in it, as the parser has failed, but it may be followed.
			p.spare = {a = &p.spare, b = &p.spare, c = &p.spare, d = &p.spare}
			return &p.spare
		}
		chunk[0].before = (^Chunk)(p.chunk)
		p.chunk, p.chunk_used = chunk, 0
	}
	node := &(^Chunk)(p.chunk).nodes[p.chunk_used]
	p.chunk_used += 1
	node^ = {kind = kind, from = u32(p.start)}
	return node
}

// Where the tree ends for now
@(private="file")
Tree_Mark :: struct {
	chunk: rawptr,
	used:  int,
}

// Takes all away that was added since.
@(private="file")
tree_cut :: proc "contextless" (p: ^Parser, mark: Tree_Mark) {
	for p.chunk != mark.chunk && p.chunk != nil {
		before := (^Chunk)(p.chunk).before
		raw_free(p.vm, p.chunk)
		p.chunk = before
	}
	p.chunk_used = mark.used
}

@(private)
parser_free :: proc "contextless" (p: ^Parser) {
	for p.chunk != nil {
		before := (^Chunk)(p.chunk).before
		raw_free(p.vm, p.chunk)
		p.chunk = before
	}
	raw_free(p.vm, p.evals.items)
	p.evals = {}
}

// Nodes in the order in which they are added
@(private)
List :: struct {
	first, last: ^Node,
}

@(private)
list_add :: proc "contextless" (l: ^List, node: ^Node) {
	if l.first == nil {
		l.first = node
	} else {
		l.last.next = node
	}
	l.last = node
}

@(private="file")
take :: proc "contextless" (p: ^Parser, token: Token) -> bool {
	if p.token == token {
		next(p)
		return true
	}
	return false
}

@(private="file")
unexpected :: proc "contextless" (p: ^Parser) {
	#partial switch p.token {
	case .End:    lexer_fail(p, "Unexpected end of input")
	case .Name:   lexer_fail(p, "Unexpected identifier '", p.value)
	case .Number: lexer_fail(p, "Unexpected number")
	case .String: lexer_fail(p, "Unexpected string")
	case:
		s := string_new(p.vm, p.source[p.start:min(p.at, len(p.source))], true)
		lexer_fail(p, "Unexpected token '", string_value(s) if s != nil else UNDEFINED)
	}
}

@(private="file")
expect :: proc "contextless" (p: ^Parser, token: Token) {
	if !take(p, token) {
		unexpected(p)
	}
}

// The end of a statement, which may be left out
// https://262.ecma-international.org/11.0/#sec-rules-of-automatic-semicolon-insertion
@(private="file")
semicolon :: proc "contextless" (p: ^Parser) {
	if p.token == .Semicolon {
		next(p)
	} else if p.token != .Close_Brace && p.token != .End && !p.newline {
		unexpected(p)
	}
}

// Whatever calls itself asks this first. False if it has to end.
@(private)
nested :: proc "contextless" (p: ^Parser) -> bool {
	if !p.failed && !stack_check(p.vm) {
		lexer_fail(p, "")
	}
	return !p.failed
}

@(private)
parse_program :: proc "contextless" (p: ^Parser) -> ^Node {
	if len(p.source) > 1 && p.source[:2] == "#!" {
		line_skip(p)
	}
	program := node_new(p, .Function)
	program.traits = {.Program} if p.goal != .Module else {.Program, .Async}
	if p.goal == .Eval {
		program.traits += {.Eval_Vars}
	}
	if .Eval in p.around { // What `this` and `arguments` are is known around it.
		program.traits += {.Arrow}
	}
	p.function = program
	next(p)
	program.b = body_parse(p, .End)
	if p.goal == .Script && !p.failed {
		names: Name_Set
		block_names_add(p, &names, program.b, true)
		for n := program.b; n != nil && !p.failed; n = n.next {
			if n.kind == .Function && .Statement in n.flags {
				if before, has := set_has(p.vm, &names, n.value); has {
					redeclared(p, n.value, max(before, n.from))
				}
			}
		}
		vars_check(p, nil, &names)
	}
	if p.goal == .Module && !p.failed {
		module_finish(p, program)
	}
	if p.goal == .Function && !p.failed {
		only := program.b
		if only == nil || only.next != nil || only.kind != .Expression || only.a.kind != .Function || int(only.a.to) != len(p.source) - 1 {
			lexer_fail(p, "Unexpected token '}'")
			if only != nil && only.kind == .Expression && only.a.kind == .Function {
				p.why_at = int(only.a.to) - 1
			}
			return program
		}
		only.a.flags += {.Statement} // Its name is no variable in it.
	}
	return program
}

// The statements of a function, which may begin with "use strict"
// https://262.ecma-international.org/11.0/#sec-directive-prologues-and-the-use-strict-directive
@(private="file")
body_parse :: proc "contextless" (p: ^Parser, end: Token) -> ^Node {
	statements: List
	prologue, has_octal := true, false
	for p.token != end && !p.failed {
		if prologue {
			if p.token == .String && is_use_strict(p) {
				for param := p.function.a; param != nil; param = param.next {
					if param.kind != .Name {
						lexer_fail(p, "Illegal 'use strict' directive in function with non-simple parameter list")
					}
				}
				p.strict = true
				if has_octal {
					octal_fail(p)
				}
			} else if p.token != .String {
				prologue = false
			}
			has_octal |= p.escaped
		}
		is_item := (p.token == .Import && !import_is_expression(p) || p.token == .Export) && p.goal == .Module && .Program in p.function.traits
		node := module_item_parse(p) if is_item else statement_parse(p)
		if .Program in p.function.traits && p.goal != .Module {
			using_refuse(p, node)
		}
		list_add(&statements, node)
	}
	if p.strict {
		p.function.traits += {.Strict}
	}
	if .In_Field in p.state && .Program in p.function.traits && .Has_Arguments in p.function.traits {
		lexer_fail(p, "'arguments' is not allowed in class field initializer or static initialization block")
	}
	return statements.first
}

// https://262.ecma-international.org/11.0/#sec-additional-syntax-string-literals
@(private="file")
octal_fail :: proc "contextless" (p: ^Parser) {
	lexer_fail(p, "Octal literals and escape sequences are not allowed in strict mode")
}

@(private="file")
is_use_strict :: proc "contextless" (p: ^Parser) -> bool {
	if p.at - p.start != len("use strict") + 2 || p.source[p.start + 1:p.at - 1] != "use strict" {
		return false
	}
	ahead := p.lexer
	next(&ahead)
	return ahead.token == .Semicolon || ahead.token == .Close_Brace || ahead.token == .End || ahead.newline && ahead.token != .Dot && ahead.token != .Open_Paren && ahead.token != .Comma
}

@(private="file")
is_name :: proc "contextless" (p: ^Parser) -> bool {
	#partial switch p.token {
	case .Name:        return !p.strict || !is_strict_word(p.value)
	case .Let:         return !p.strict
	case .Yield:       return !p.strict && .Generator not_in p.function.traits
	case .Await:
		p.awaits += 1
		return .Async not_in p.function.traits && !p.is_module
	}
	return false
}

@(private="file")
name_is :: proc "contextless" (p: ^Parser, name: Name) -> bool {
	return p.token == .Name && !p.escaped && p.value == p.vm.names[name]
}

@(private="file")
ahead_is :: proc "contextless" (p: ^Parser) -> Lexer {
	ahead := p.lexer
	next(&ahead)
	return ahead
}

@(private="file")
import_is_expression :: #force_no_inline proc "contextless" (p: ^Parser) -> bool {
	token := ahead_is(p).token
	return token == .Open_Paren || token == .Dot
}

// Whether `let` declares nothing. It never does where only a statement can be, but `let [` is a mistake there. A procedure of
// its own, as statements are in each other and what is ahead takes a lot of the stack.
@(private="file")
let_is_name :: #force_no_inline proc "contextless" (p: ^Parser, is_body := false) -> bool {
	if p.strict || p.escaped { // With an escape it is no keyword, and in strict code no name either.
		return p.escaped
	}
	#partial switch ahead_is(p).token {
	case .Open_Bracket: return false
	case .Colon:        return !is_body // a label, which `statement_read` takes
	case .Open_Brace, .Name, .Await, .Yield, .Let: return is_body
	}
	return true
}

/*
Whether a declaration with `using` or `await using` begins here. Both words can be names too, so what comes behind them on the
same line has to be one. In the head of a loop, `using of` goes through something and calls what it finds `using`.
https://tc39.es/ecma262/#prod-UsingDeclaration
https://tc39.es/ecma262/#prod-ForInOfStatement
*/
@(private="file")
using_begins :: proc "contextless" (p: ^Parser, in_head := false) -> bool {
	return (name_is(p, .Using) || p.token == .Await && !p.escaped && .Async in p.function.traits) && using_ahead(p, in_head)
}

@(private="file")
using_ahead :: #force_no_inline proc "contextless" (p: ^Parser, in_head: bool) -> bool {
	ahead := p.lexer
	next(&ahead)
	if p.token == .Await {
		if ahead.newline || ahead.token != .Name || ahead.escaped || ahead.value != p.vm.names[.Using] {
			return false
		}
		next(&ahead)
	}
	if ahead.newline || ahead.token != .Name && ahead.token != .Let && ahead.token != .Await && ahead.token != .Yield {
		return false
	}
	if in_head && p.token == .Name && ahead.token == .Name && !ahead.escaped && ahead.value == p.vm.names[.Of] {
		next(&ahead)
		return ahead.token == .Assign || ahead.token == .Comma || ahead.token == .Semicolon
	}
	return true
}

// Where it would be unclear when the scope ends: directly in a script, and behind a `case`.
// https://tc39.es/ecma262/#sec-scripts-static-semantics-early-errors
// https://tc39.es/ecma262/#sec-switch-statement-static-semantics-early-errors
@(private="file")
using_refuse :: proc "contextless" (p: ^Parser, node: ^Node) {
	if .Using in node.flags && !p.failed {
		lexer_fail(p, "A 'using' declaration is not allowed here without a block around it")
		p.why_at = int(node.from)
	}
}

COVER_WHY :: "Invalid shorthand property initializer or duplicate __proto__ field"

@(private="file")
statement_parse :: proc "contextless" (p: ^Parser) -> ^Node {
	if !nested(p) {
		return node_new(p, .Empty)
	}
	node := statement_read(p)
	if p.cover {
		lexer_fail(p, COVER_WHY)
	}
	return node
}

@(private="file")
block_parse :: proc "contextless" (p: ^Parser) -> ^Node {
	block := node_new(p, .Block)
	before := p.function.c
	expect(p, .Open_Brace)
	statements: List
	for p.token != .Close_Brace && !p.failed {
		list_add(&statements, statement_parse(p))
	}
	expect(p, .Close_Brace)
	block_check(p, before, statements.first)
	hoist_all(p, statements.first)
	block.a = statements.first
	return block
}

// Outside of strict mode a function in a block is a variable of the whole function too.
// https://262.ecma-international.org/11.0/#sec-block-level-function-declarations-web-legacy-compatibility-semantics
@(private="file")
hoist :: proc "contextless" (p: ^Parser, node: ^Node) {
	if p.strict || node.kind != .Function || .Statement not_in node.flags || node.traits & {.Generator, .Async} != {} || p.failed {
		return
	}
	node.flags += {.Hoisted}
	name := node_new(p, .Name)
	name.value = node.value
	if p.failed {
		return
	}
	name.flags, name.a = {.Hoisted}, node
	name.next = p.function.c
	p.function.c = name
}

@(private="file")
hoist_all :: proc "contextless" (p: ^Parser, statements: ^Node) {
	for node := statements; node != nil && !p.strict; node = node.next {
		hoist(p, node)
	}
}

// Notes what the statements of a block declare for it alone. Those of a script or function have their functions as variables, and a
// module does not.
@(private="file")
block_names_add :: proc "contextless" (p: ^Parser, names: ^Name_Set, statements: ^Node, is_body := false, is_module := false) {
	for n := statements; n != nil && !p.failed; n = n.next {
		if n.kind == .Declare && n.token != .Var {
			for d := n.a; d != nil; d = d.next {
				target_names_add(p, names, d.a, is_body)
			}
		} else if (n.kind == .Class || n.kind == .Function && (!is_body || is_module)) && .Statement in n.flags {
			block_name_add(p, names, n.value, n.from, is_body)
		}
	}
}

@(private="file")
block_name_add :: proc "contextless" (p: ^Parser, names: ^Name_Set, name: Value, from: u32, once: bool) {
	if before, has := set_has(p.vm, names, name); has && once {
		redeclared(p, name, max(before, from))
	} else if !set_add(p.vm, names, name, from) {
		lexer_fail(p, "")
	}
}

@(private="file")
target_names_add :: proc "contextless" (p: ^Parser, names: ^Name_Set, target: ^Node, once := false) {
	if target == nil || p.failed {
		return
	}
	#partial switch target.kind {
	case .Name: block_name_add(p, names, target.value, target.from, once)
	case .Default, .Rest: target_names_add(p, names, target.a, once)
	case .Property: target_names_add(p, names, target.b, once)
	case .Object_Pattern, .Array_Pattern:
		for item := target.a; item != nil; item = item.next {
			target_names_add(p, names, item, once)
		}
	}
}

@(private="file")
redeclared :: proc "contextless" (p: ^Parser, name: Value, from: u32) {
	if !p.failed {
		lexer_fail(p, "Identifier has already been declared: '", name)
		p.why_at = int(from)
	}
}

/*
A `var` in a block belongs to the whole function, so the block cannot have the name for itself. A function of a block is only one
of the whole function too if a `var` in its place would be no mistake. This is for all that were read since `before`.
https://262.ecma-international.org/11.0/#sec-block-static-semantics-early-errors
https://262.ecma-international.org/11.0/#sec-web-compat-functiondeclarationinstantiation
*/
@(private="file")
vars_check :: proc "contextless" (p: ^Parser, before: ^Node, names: ^Name_Set) {
	defer names_free(p.vm, &names.more)
	if names.count == 0 {
		return
	}
	count := 0
	for link := &p.function.c; link^ != before && link^ != nil && !p.failed; count += 1 {
		name := link^
		if from, has := set_has(p.vm, names, name.value); has {
			if .Hoisted not_in name.flags {
				redeclared(p, name.value, max(from, name.from))
				return
			}
			name.a.flags -= {.Hoisted}
			link^ = name.next
			continue
		}
		link = &name.next
	}
	if !burn(p.vm, count >> 3) { // They are looked at again for each block around.
		lexer_fail(p, "")
	}
}

@(private="file")
block_check :: #force_no_inline proc "contextless" (p: ^Parser, before, statements: ^Node, target: ^Node = nil) {
	if p.function.c == before || p.failed {
		return
	}
	names: Name_Set
	block_names_add(p, &names, statements)
	target_names_add(p, &names, target)
	vars_check(p, before, &names)
}

// What is caught is one scope with the block behind it, but that can have a `var` of the same name if it is no pattern.
// https://262.ecma-international.org/11.0/#sec-variablestatements-in-catch-blocks
@(private="file")
caught_check :: #force_no_inline proc "contextless" (p: ^Parser, before, target, statements: ^Node) {
	names: Name_Set
	block_names_add(p, &names, statements)
	target_names_add(p, &names, target, true)
	names_free(p.vm, &names.more)
	if target.kind != .Name {
		block_check(p, before, nil, target)
	}
}

// What belongs to an `if`. A function there is as if it were in a block.
// https://262.ecma-international.org/11.0/#sec-functiondeclarations-in-ifstatement-statement-clauses
@(private="file")
branch_parse :: proc "contextless" (p: ^Parser) -> ^Node {
	is_function := p.token == .Function
	if is_function && p.strict {
		unexpected(p)
	}
	if !is_function {
		return body_statement_parse(p)
	}
	node := statement_parse(p)
	if node.traits & {.Generator, .Async} != {} {
		lexer_fail(p, "Generators and async functions can only be declared at top level or in a block")
	}
	hoist(p, node)
	block := node_new(p, .Block)
	block.a = node
	return block
}

// What a loop repeats is no declaration: https://262.ecma-international.org/11.0/#prod-Statement
@(private="file")
body_statement_parse :: proc "contextless" (p: ^Parser) -> ^Node {
	if p.token == .Let && let_is_name(p, true) {
		node := node_new(p, .Expression)
		node.a = expression_parse(p)
		semicolon(p)
		return node
	}
	node := statement_parse(p)
	inner := node
	for inner.kind == .Labelled {
		inner = inner.a
	}
	is_lexical := inner.kind == .Declare && inner.token != .Var
	if is_lexical || (inner.kind == .Function || inner.kind == .Class) && .Statement in inner.flags {
		lexer_fail(p, "Declarations are not allowed in a single-statement context")
	}
	return node
}

@(private="file")
parens_parse :: proc "contextless" (p: ^Parser) -> ^Node {
	expect(p, .Open_Paren)
	node := expression_parse(p)
	expect(p, .Close_Paren)
	return node
}

// Each name asks all that are around it, so with many of them a small script would become long code and take long to compile. The
// scopes that the host gives count too.
@(private)
WITHS_MOST :: 32
#assert(WITHS_MOST <= int(max(u8))) // Lazy.withs and Local.withs

@(private="file")
statement_read :: proc "contextless" (p: ^Parser) -> ^Node {
	begins := p.token
	if begins == .Let && let_is_name(p) {
		begins = .Name
	} else if using_begins(p) {
		begins = .Const
	}
	#partial switch begins {
	case .Open_Brace:
		return block_parse(p)
	case .Semicolon:
		node := node_new(p, .Empty)
		next(p)
		return node
	case .Var, .Const, .Let:
		node := declare_parse(p)
		for d := node.a; d != nil && !p.failed; d = d.next {
			if d.b == nil && (node.token == .Const || d.a.kind != .Name) {
				lexer_fail(p, "Missing initializer in declaration")
			}
		}
		semicolon(p)
		return node
	case .Function:
		return function_parse(p, true, {}, u32(p.start))
	case .Class:
		node := class_parse(p)
		node.flags += {.Statement}
		if node.value == UNDEFINED {
			unexpected(p)
		}
		return node
	case .If:
		// `else if` goes on in here, as there can be many of them.
		first := node_new(p, .If)
		node := first
		for {
			next(p)
			node.a = parens_parse(p)
			node.b = branch_parse(p)
			if !take(p, .Else) {
				break
			}
			if p.token != .If {
				node.c = branch_parse(p)
				break
			}
			node.c = node_new(p, .If)
			node = node.c
		}
		return first
	case .For:
		return for_parse(p)
	case .While:
		node := node_new(p, .While)
		next(p)
		node.a = parens_parse(p)
		node.d = body_statement_parse(p)
		return node
	case .Do:
		node := node_new(p, .Do)
		next(p)
		node.d = body_statement_parse(p)
		expect(p, .While)
		node.a = parens_parse(p)
		// https://262.ecma-international.org/11.0/#sec-rules-of-automatic-semicolon-insertion
		take(p, .Semicolon) // not needed here, even without a new line
		return node
	case .Return, .Throw:
		node := node_new(p, .Return if p.token == .Return else .Throw)
		if node.kind == .Return && (.Program in p.function.traits || .Static_Block in p.function.flags) {
			lexer_fail(p, "Illegal return statement")
		}
		next(p)
		if node.kind == .Throw {
			if p.newline {
				lexer_fail(p, "Illegal newline after throw")
			}
			node.a = expression_parse(p)
		} else if p.token != .Semicolon && p.token != .Close_Brace && p.token != .End && !p.newline {
			node.a = expression_parse(p)
		}
		semicolon(p)
		return node
	case .Break, .Continue:
		node := node_new(p, .Break if p.token == .Break else .Continue)
		next(p)
		node.value = HOLE
		if is_name(p) && !p.newline {
			node.value = p.value
			next(p)
		}
		semicolon(p)
		return node
	case .Try:
		node := node_new(p, .Try)
		next(p)
		node.a = block_parse(p)
		if take(p, .Catch) {
			if take(p, .Open_Paren) {
				node.b = binding_parse(p)
				expect(p, .Close_Paren)
			}
			before := p.function.c
			node.c = block_parse(p)
			if node.b != nil {
				caught_check(p, before, node.b, node.c.a)
			}
		}
		if take(p, .Finally) {
			node.d = block_parse(p)
		}
		if node.c == nil && node.d == nil {
			lexer_fail(p, "Missing catch or finally after try")
		}
		return node
	case .Switch:
		return switch_parse(p)
	case .Debugger:
		node := node_new(p, .Empty)
		next(p)
		semicolon(p)
		return node
	case .With:
		if p.strict {
			lexer_fail(p, "Strict mode code may not include a with statement")
		}
		node := node_new(p, .With)
		next(p)
		node.a = parens_parse(p)
		p.withs += 1
		if p.withs > WITHS_MOST {
			lexer_fail(p, "Too many 'with' in each other")
		}
		node.d = body_statement_parse(p)
		p.withs -= 1
		return node
	case .Import, .Export:
		if p.token == .Export || !import_is_expression(p) {
			lexer_fail(p, "Cannot use import and export statements outside a module, or inside of others")
		}
	case .Name, .Await, .Yield:
		#partial switch what_follows(p) {
		case .Function:
			from := u32(p.start)
			next(p)
			return function_parse(p, true, {.Async}, from)
		case .Colon:
			return labelled_parse(p)
		}
	}
	node := node_new(p, .Expression)
	node.a = expression_parse(p)
	semicolon(p)
	return node
}

// What makes more of a name than an expression, or End. A look ahead is large, so none stays on the stack.
@(private="file")
what_follows :: #force_no_inline proc "contextless" (p: ^Parser) -> Token {
	ahead := ahead_is(p)
	if ahead.token == .Colon || ahead.token == .Function && !ahead.newline && name_is(p, .Async) {
		return ahead.token
	}
	return .End
}

@(private="file")
labelled_parse :: #force_no_inline proc "contextless" (p: ^Parser) -> ^Node {
	if !is_name(p) {
		unexpected(p)
	}
	node := node_new(p, .Labelled)
	node.value = p.value
	next(p)
	next(p)
	// https://262.ecma-international.org/11.0/#sec-labelled-statements-static-semantics-early-errors
	if p.token == .Let && let_is_name(p, true) {
		node.a = body_statement_parse(p)
		return node
	}
	node.a = statement_parse(p)
	if node.a.kind == .Function && (node.a.traits & {.Generator, .Async} != {} || p.strict) {
		lexer_fail(p, "Generators, async functions, and functions in strict mode cannot have a label")
	} else if node.a.kind == .Class || node.a.kind == .Declare && node.a.token != .Var {
		lexer_fail(p, "Declarations can not have a label")
	}
	return node
}

@(private="file")
switch_parse :: proc "contextless" (p: ^Parser) -> ^Node {
	node := node_new(p, .Switch)
	before := p.function.c
	next(p)
	node.a = parens_parse(p)
	expect(p, .Open_Brace)
	cases: List
	has_default := false
	for p.token != .Close_Brace && !p.failed {
		clause := node_new(p, .Case)
		if take(p, .Case) {
			clause.a = expression_parse(p)
		} else {
			expect(p, .Default)
			if has_default {
				lexer_fail(p, "More than one default clause in switch statement")
			}
			has_default = true
		}
		expect(p, .Colon)
		statements: List
		for p.token != .Case && p.token != .Default && p.token != .Close_Brace && !p.failed {
			statement := statement_parse(p)
			using_refuse(p, statement)
			list_add(&statements, statement)
		}
		clause.b = statements.first
		list_add(&cases, clause)
	}
	expect(p, .Close_Brace)
	switch_check(p, before, cases.first)
	for clause := cases.first; clause != nil; clause = clause.next {
		hoist_all(p, clause.b)
	}
	node.b = cases.first
	return node
}

@(private="file")
switch_check :: #force_no_inline proc "contextless" (p: ^Parser, before, clauses: ^Node) {
	names: Name_Set
	for clause := clauses; clause != nil; clause = clause.next {
		block_names_add(p, &names, clause.b)
	}
	vars_check(p, before, &names)
}

// Up to the end of its last value, without the semicolon. If it begins with a name or `await`, that is a `using`.
@(private="file")
declare_parse :: proc "contextless" (p: ^Parser) -> ^Node {
	node := node_new(p, .Declare)
	node.token = p.token
	if p.token == .Await {
		node.flags += {.Awaits}
		p.stops += 1
		next(p)
	}
	if p.token == .Name {
		node.flags += {.Using}
		node.token = .Const
	}
	next(p)
	declarators: List
	for !p.failed {
		if .Using in node.flags && (p.token == .Open_Brace || p.token == .Open_Bracket) {
			unexpected(p) // It takes no patterns.
		}
		d := node_new(p, .Declarator)
		d.a = binding_parse(p)
		if node.token == .Var {
			vars_add(p, d.a)
		} else if !p.strict && !p.failed && has_let(d.a) {
			lexer_fail(p, "let is disallowed as a lexically bound name")
		}
		if take(p, .Assign) {
			d.b = assign_parse(p)
		}
		list_add(&declarators, d)
		if !take(p, .Comma) {
			break
		}
	}
	node.a = declarators.first
	return node
}

// https://262.ecma-international.org/11.0/#sec-let-and-const-declarations-static-semantics-early-errors
@(private="file")
has_let :: proc "contextless" (target: ^Node) -> bool {
	#partial switch target.kind {
	case .Name: return is_string(target.value) && Token(as_string(target.value).extra) == .Let
	case .Default, .Rest: return has_let(target.a)
	case .Property: return has_let(target.b)
	case .Object_Pattern, .Array_Pattern:
		for item := target.a; item != nil; item = item.next {
			if has_let(item) {
				return true
			}
		}
	}
	return false
}

// Notes the names in a target as variables of the function
// https://262.ecma-international.org/11.0/#sec-variable-statement
@(private="file")
vars_add :: proc "contextless" (p: ^Parser, target: ^Node) {
	if target == nil || p.failed {
		return
	}
	#partial switch target.kind {
	case .Name:
		name := node_new(p, .Name)
		name.value, name.from = target.value, target.from
		if name != &p.spare {
			name.next = p.function.c
			p.function.c = name
		}
	case .Default, .Rest: vars_add(p, target.a)
	case .Property: vars_add(p, target.b)
	case .Object_Pattern, .Array_Pattern:
		for item := target.a; item != nil; item = item.next {
			vars_add(p, item)
		}
	}
}

@(private="file")
for_parse :: proc "contextless" (p: ^Parser) -> ^Node {
	node := node_new(p, .For)
	next(p)
	if p.token == .Await && .Async in p.function.traits {
		node.flags += {.Awaits}
		p.stops += 1
		next(p)
	}
	expect(p, .Open_Paren)
	p.no_in = true
	is_let := p.token == .Let
	if p.token == .Var || is_let && !let_is_name(p) || p.token == .Const || using_begins(p, true) {
		node.a = declare_parse(p)
	} else if p.token != .Semicolon {
		node.a = expression_parse(p)
	}
	p.no_in = false
	if p.token == .In || name_is(p, .Of) {
		node.kind = .For_In if p.token == .In else .For_Of
		if node.a == nil || is_let && node.kind == .For_Of && node.a.kind != .Declare || node.kind == .For_In && .Awaits in node.flags || node.kind == .For_Of && .Awaits not_in node.flags && node.a.kind == .Name && node.a.value == p.vm.names[.Async] && .Parens not_in node.a.flags {
			// `for (async of` would be the start of an arrow function, and `for (let of` that of a declaration.
			// https://262.ecma-international.org/12.0/#sec-for-in-and-for-of-statements
			unexpected(p)
		} else if node.a.kind == .Declare {
			// https://262.ecma-international.org/11.0/#sec-initializers-in-forin-statement-heads
			has_value := node.kind == .For_In && node.a.token == .Var && !p.strict && node.a.a != nil && node.a.a.a.kind == .Name
			if d := node.a.a; d == nil || d.next != nil || d.b != nil && !has_value || node.kind == .For_In && .Using in node.a.flags {
				lexer_fail(p, "Invalid left-hand side in for-loop")
			}
		} else if node.a.kind == .Assign {
			lexer_fail(p, "Invalid left-hand side in for-loop")
		} else if !is_call_place(p, node.a) {
			node.a = pattern_from(p, node.a, false)
			p.cover = false
		}
		next(p)
		node.b = expression_parse(p) if node.kind == .For_In else assign_parse(p)
	} else {
		if .Awaits in node.flags {
			unexpected(p)
		}
		if node.a != nil && node.a.kind == .Declare {
			for d := node.a.a; d != nil && !p.failed; d = d.next {
				if d.b == nil && (node.a.token == .Const || d.a.kind != .Name) {
					lexer_fail(p, "Missing initializer in declaration")
				}
			}
		}
		expect(p, .Semicolon)
		functions := p.functions
		if p.token != .Semicolon {
			node.b = expression_parse(p)
		}
		expect(p, .Semicolon)
		if p.token != .Close_Paren {
			node.c = expression_parse(p)
		}
		if p.functions != functions {
			node.flags += {.Closures}
		}
	}
	expect(p, .Close_Paren)
	before := p.function.c
	node.d = body_statement_parse(p)
	if node.a != nil && node.a.kind == .Declare && node.a.token != .Var {
		block_check(p, before, node.a)
	}
	return node
}

// -- Functions and classes --

// A name or a pattern that is declared
// https://262.ecma-international.org/11.0/#sec-destructuring-binding-patterns
@(private="file")
binding_parse :: proc "contextless" (p: ^Parser) -> ^Node {
	if is_name(p) {
		node := node_new(p, .Name)
		node.value = p.value
		name_check(p, p.value)
		next(p)
		return node
	}
	if p.token != .Open_Brace && p.token != .Open_Bracket {
		unexpected(p)
		return node_new(p, .Name)
	}
	cover, no_in := p.cover, p.no_in
	p.no_in = false
	node := pattern_from(p, primary_parse(p), true)
	p.cover, p.no_in = cover, no_in
	return node
}

@(private="file")
params_parse :: proc "contextless" (p: ^Parser) -> ^Node {
	expect(p, .Open_Paren)
	stops := p.stops
	params: List
	for p.token != .Close_Paren && !p.failed {
		if p.token == .Dots {
			rest := node_new(p, .Rest)
			next(p)
			rest.a = binding_parse(p)
			list_add(&params, rest)
			break
		}
		target := binding_parse(p)
		if p.token == .Assign {
			next(p)
			node := node_new(p, .Default)
			node.a, node.b = target, assign_parse(p)
			target = node
		}
		list_add(&params, target)
		if !take(p, .Comma) {
			break
		}
	}
	expect(p, .Close_Paren)
	stops_check(p, stops)
	return params.first
}

// https://262.ecma-international.org/11.0/#sec-generator-function-definitions-static-semantics-early-errors and the same for
// arrow functions
@(private="file")
stops_check :: proc "contextless" (p: ^Parser, stops: int) {
	if p.stops != stops {
		lexer_fail(p, "Yield and await expressions are not allowed in formal parameters")
	}
}

@(private="file")
Outside :: struct {
	function:             ^Node,
	strict, no_in, cover: bool,
	state:                bit_set[Around_Flag; u8],
	stops, awaits:        int,
}

@(private="file")
function_begin :: proc "contextless" (p: ^Parser, node: ^Node) -> Outside {
	outside := Outside{p.function, p.strict, p.no_in, p.cover, p.state, p.stops, p.awaits}
	if .Arrow not_in node.traits {
		p.state = {.In_Function, .In_Method} if node.traits & {.Method, .Class} != {} else {.In_Function}
	}
	if _, has_vars := eval_find(p, node.from); has_vars {
		node.traits += {.Eval_Vars}
	}
	if .Eval_Vars in node.traits {
		p.withs += 1
		if p.withs > WITHS_MOST {
			lexer_fail(p, "Too many functions with 'eval' in each other")
		}
	}
	p.function, p.no_in, p.cover = node, false, false
	p.functions += 1
	return outside
}

@(private="file")
function_end :: proc "contextless" (p: ^Parser, outside: Outside) {
	// `arguments` in an arrow function is that of the function around it.
	if .Arrow in p.function.traits && .Has_Arguments in p.function.traits {
		outside.function.traits += {.Has_Arguments}
	}
	if .Arrow in p.function.traits && .Has_Eval in p.function.traits {
		outside.function.traits += {.Has_Eval}
	}
	if .Eval_Vars in p.function.traits {
		p.withs -= 1
	}
	params_check(p, p.function)
	if p.function.traits & {.Method, .Class, .Arrow} == {} && p.function.value != UNDEFINED {
		name_check(p, p.function.value)
	}
	p.function, p.strict, p.no_in, p.cover = outside.function, outside.strict, outside.no_in, outside.cover
	p.state, p.stops, p.awaits = outside.state, outside.stops, outside.awaits
}

// Two of the same name are for old functions only.
// https://262.ecma-international.org/11.0/#sec-function-definitions-static-semantics-early-errors
// https://262.ecma-international.org/11.0/#sec-arrow-function-definitions-static-semantics-early-errors
@(private="file")
params_check :: #force_no_inline proc "contextless" (p: ^Parser, function: ^Node) {
	if p.failed {
		return
	}
	is_plain := true
	for param := function.a; param != nil; param = param.next {
		is_plain &&= param.kind == .Name
	}
	if is_plain && !p.strict && function.traits & {.Arrow, .Method} == {} {
		return
	}
	names: Name_Set
	for param := function.a; param != nil; param = param.next {
		names_check(p, param, &names)
	}
	names_free(p.vm, &names.more)
}

// All names in a parameter
@(private="file")
names_check :: proc "contextless" (p: ^Parser, target: ^Node, names: ^Name_Set) {
	if target == nil || p.failed {
		return
	}
	#partial switch target.kind {
	case .Name:
		name_check(p, target.value)
		if _, has := set_has(p.vm, names, target.value); has {
			lexer_fail(p, "Duplicate parameter name not allowed in this context")
		} else if !set_add(p.vm, names, target.value) {
			lexer_fail(p, "")
		}
	case .Default, .Rest: names_check(p, target.a, names)
	case .Property: names_check(p, target.b, names)
	case .Object_Pattern, .Array_Pattern:
		for item := target.a; item != nil; item = item.next {
			names_check(p, item, names)
		}
	}
}

// Of what is declared or gets a value
// https://262.ecma-international.org/11.0/#sec-identifiers-static-semantics-early-errors
@(private="file")
name_check :: proc "contextless" (p: ^Parser, name: Value) {
	if p.strict && (name == p.vm.names[.Eval] || name == p.vm.names[.Arguments]) {
		lexer_fail(p, "Unexpected eval or arguments in strict mode")
	} else if p.strict && is_strict_word(name) {
		lexer_fail(p, "Unexpected strict mode reserved word")
	}
}

// From the parenthesis on
@(private)
function_rest_parse :: proc "contextless" (p: ^Parser, node: ^Node, stays := false) {
	start := function_start(p, node)
	outside := function_begin(p, node)
	brace := p.brace
	p.brace = 0
	node.a = params_parse(p)
	// https://262.ecma-international.org/11.0/#prod-MethodDefinition
	if .Getter in node.flags && node.a != nil {
		lexer_fail(p, "Getter must not have any formal parameters")
	} else if .Setter in node.flags && (node.a == nil || node.a.next != nil || node.a.kind == .Rest) {
		lexer_fail(p, "Setter must have exactly one formal parameter")
	}
	if brace != 0 && p.start != brace {
		unexpected(p)
	}
	expect(p, .Open_Brace)
	node.b = body_parse(p, .Close_Brace)
	function_end(p, outside)
	expect(p, .Close_Brace)
	node.to = uint(p.ended)
	if !stays {
		function_put_off(p, node, start)
	}
}

/*
The tree of a function is large, and most functions of a page are never called. So each is only checked as soon as it is
read, as its mistakes are those of the script, and what is kept is where it is and which variables around it it needs. It
is read again when it is called for the first time.
*/
@(private="file")
Function_Start :: struct {
	at:     u32,
	mark:   Tree_Mark,
	supers: int,
	is_now: bool, // it is called at once, so nothing would be saved
}

@(private="file")
function_start :: proc "contextless" (p: ^Parser, node: ^Node) -> Function_Start {
	return {u32(p.start), {p.chunk, p.chunk_used}, p.supers, p.called_at == int(node.from) + 1}
}

@(private="file")
function_put_off :: proc "contextless" (p: ^Parser, node: ^Node, start: Function_Start) {
	// What calls `super` for the constructor around it has to be compiled with that.
	if p.failed || start.is_now || .Arrow in node.traits && p.supers != start.supers {
		return
	}
	lazy := function_scan(p, node)
	if lazy == nil {
		return
	}
	lazy.at = start.at
	tree_cut(p, start.mark)
	node.a, node.b, node.lazy = nil, nil, lazy
	node.traits += {.Lazy}
}

@(private="file")
function_parse :: proc "contextless" (p: ^Parser, is_statement: bool, traits: bit_set[Code_Flag; u16], from: u32) -> ^Node {
	node := node_new(p, .Function)
	node.traits, node.from = traits, from
	node.flags = {.Statement} if is_statement else {}
	next(p)
	if take(p, .Multiply) {
		node.traits += {.Generator}
	}
	// The name of a declaration belongs to what is around it, and that of an expression to the function itself.
	is_free := !is_statement && (!p.strict && p.token == .Yield || p.token == .Await)
	if is_free && (.Generator if p.token == .Yield else .Async) in node.traits {
		unexpected(p)
	}
	if is_free || is_name(p) {
		node.value = p.value
		next(p)
	}
	function_rest_parse(p, node)
	return node
}

@(private="file")
method_parse :: proc "contextless" (p: ^Parser, traits: bit_set[Code_Flag; u16], member: ^Node) -> ^Node {
	node := node_new(p, .Function)
	node.traits, node.from = traits if .Class in traits else traits + {.Method}, member.from
	node.flags = member.flags & {.Getter, .Setter}
	function_rest_parse(p, node)
	return node
}

// From the arrow on
@(private="file")
arrow_parse :: proc "contextless" (p: ^Parser, params: ^Node, from: u32, traits: bit_set[Code_Flag; u16] = {}) -> ^Node {
	node := node_new(p, .Function)
	node.traits, node.from = traits + {.Arrow}, from
	node.a = params
	no_in := p.no_in
	start := function_start(p, node)
	start.at = from
	outside := function_begin(p, node)
	if p.eval_at > int(from) { // among the parameters, which were read as if they were none
		node.traits += {.Has_Eval}
		if !p.strict && .Eval_Vars not_in node.traits {
			eval_add(p, from)
		}
	}
	next(p)
	if take(p, .Open_Brace) {
		node.b = body_parse(p, .Close_Brace)
		function_end(p, outside)
		expect(p, .Close_Brace)
		node.to = uint(p.ended)
		function_put_off(p, node, start)
		return node
	}
	p.no_in = no_in
	node.flags += {.Lone_Expression}
	node.b = assign_parse(p)
	node.to = uint(p.ended)
	if p.strict {
		node.traits += {.Strict}
	}
	cover := p.cover
	function_end(p, outside)
	p.cover |= cover
	if !no_in && !cover {
		function_put_off(p, node, start)
	}
	return node
}

@(private="file")
class_parse :: proc "contextless" (p: ^Parser) -> ^Node {
	node := node_new(p, .Class)
	p.functions += 1
	strict := p.strict
	p.strict = true
	next(p)
	if is_name(p) {
		node.value = p.value
		next(p)
	}
	if take(p, .Extends) {
		node.a = postfix_parse(p, primary_parse(p))
		if is_arrow(node.a) {
			lexer_fail(p, "Unexpected arrow function")
		}
	}
	expect(p, .Open_Brace)
	members: List
	fields: Class_Fields
	for p.token != .Close_Brace && !p.failed {
		if take(p, .Semicolon) {
			continue
		}
		member := node_new(p, .Property)
		if name_is(p, .Static) {
			#partial switch ahead := ahead_is(p); ahead.token {
			case .Open_Paren, .Assign, .Semicolon, .Close_Brace: // it is the name
			case:
				member.flags += {.Static}
				next(p)
				member.from = u32(p.start)
				if p.token == .Open_Brace {
					static_block_parse(p, &fields)
					continue
				}
			}
		}
		traits := accessor_read(p, member)
		member.a = key_parse(p, member)
		is_method := p.token == .Open_Paren
		is_constructor := member.a.kind == .String && member.flags & {.Computed, .Static, .Getter, .Setter} == {} && member.a.value == p.vm.names[.Constructor]
		if is_method && is_constructor && traits == {} {
			member.b = method_parse(p, {.Class, .Strict, .Derived} if node.a != nil else {.Class, .Strict}, member)
		} else if is_method {
			member.b = method_parse(p, traits, member)
		} else if member.flags & {.Getter, .Setter} != {} || traits != {} {
			unexpected(p)
		}
		if p.failed { // so `member` may be the spare one, which others have written to
			break
		}
		if member.a.kind == .Private_Name {
			private_add(p, &fields, member, is_method)
		}
		if !is_method {
			if field_parse(p, &fields, member) {
				list_add(&members, member) // for its key
			}
			continue
		}
		if member.a.kind == .Private_Name {
			hidden_name(&fields, member)
			field_add(p, &fields, member, true)
			list_add(&members, member)
			continue
		}
		name := member.a.value if member.a.kind == .String && .Computed not_in member.flags else UNDEFINED
		if name == p.vm.names[.Prototype] && .Static in member.flags {
			lexer_fail(p, "Classes may not have a static property named 'prototype'")
		}
		if name == p.vm.names[.Constructor] && .Static not_in member.flags {
			if node.b != nil || member.flags & {.Getter, .Setter} != {} || traits != {} {
				lexer_fail(p, "A class may only have one constructor")
			}
			node.b = member.b
			continue
		}
		list_add(&members, member)
	}
	node.c = members.first
	if node.b == nil {
		node.b = default_constructor(p, node.a != nil)
	}
	node.b.traits += {.Class, .Strict}
	if node.a != nil {
		node.b.traits += {.Derived}
	}
	node.b.traits -= {.Method}
	node.b.value = node.value
	names_free(p.vm, &fields.nodes)
	fields_end(p, &fields, node)
	p.strict = strict
	expect(p, .Close_Brace)
	node.b.from, node.b.to = node.from, uint(p.ended) // The constructor stands for all of the class.
	return node
}

/*
Fields and private names: https://262.ecma-international.org/13.0/#sec-runtime-semantics-classdefinitionevaluation

What each new object gets is the body of a function without a name, with a Field for each, that the constructor calls. The
same goes for the class itself. A key that is computed when the class is made, and a private method, wait for that in a
hidden variable of the class, whose name is a number: 0 is the function for objects.
*/
@(private="file")
Class_Fields :: struct {
	functions: [2]^Node, // for objects, and for the class itself
	methods:   [2]List, // private ones, which come first
	fields:    [2]List,
	names:     List,
	nodes:     Name_Map, // the same, once there are more than a few: where the Node of each is
	count:     int, // of names
	hidden:    i32,
}

@(private="file")
hidden_name :: proc "contextless" (f: ^Class_Fields, member: ^Node) {
	f.hidden += 1
	member.value = int_value(f.hidden)
}

@(private="file")
field_add :: proc "contextless" (p: ^Parser, f: ^Class_Fields, member: ^Node, is_method: bool) -> ^Node {
	which := int(.Static in member.flags)
	if f.functions[which] == nil {
		function := node_new(p, .Function)
		function.traits, function.value = {.Method, .Strict}, p.vm.names[.Empty]
		f.functions[which] = function
	}
	node := node_new(p, .Field)
	node.from = member.from
	node.a, node.flags, node.value = member.a, member.flags, member.value
	list_add(&f.methods[which] if is_method else &f.fields[which], node)
	return node
}

// Only a getter and a setter can share a name.
@(private="file")
private_add :: proc "contextless" (p: ^Parser, f: ^Class_Fields, member: ^Node, is_method: bool) {
	halves := member.flags & {.Getter, .Setter, .Static}
	if member.a.value == p.vm.names[.Private_Constructor] {
		lexer_fail(p, "Classes may not have a private field named '#constructor'")
	}
	at: ^int
	known: ^Node
	if f.count >= FEW_NAMES {
		at = name_add(p.vm, &f.nodes, member.a.value)
		if at == nil {
			lexer_fail(p, "")
			return
		}
		known = (^Node)(uintptr(at^)) if at^ != -1 else nil
	} else {
		for name := f.names.first; name != nil && known == nil; name = name.next {
			known = name if name.value == member.a.value else nil
		}
	}
	if known != nil {
		is_pair := halves - {.Static} != {} && known.flags ~ halves == {.Getter, .Setter}
		if !is_pair {
			lexer_fail(p, "Identifier has already been declared: '", known.value)
		}
		known.flags += {.Getter, .Setter}
		return
	}
	name := node_new(p, .Name)
	name.value, name.flags = member.a.value, halves
	if at != nil {
		at^ = int(uintptr(name))
	}
	f.count += 1
	list_add(&f.names, name)
	if f.count == FEW_NAMES {
		for node := f.names.first; node != nil && !p.failed; node = node.next {
			if to := name_add(p.vm, &f.nodes, node.value); to != nil {
				to^ = int(uintptr(node))
			} else {
				lexer_fail(p, "")
			}
		}
	}
}

// From behind its key. True if that is computed.
@(private="file")
field_parse :: proc "contextless" (p: ^Parser, f: ^Class_Fields, member: ^Node) -> bool {
	names := &p.vm.names
	is_computed := .Computed in member.flags
	if !is_computed && member.a.kind == .String && (member.a.value == names[.Constructor] || .Static in member.flags && member.a.value == names[.Prototype]) {
		lexer_fail(p, "Classes may not have a field named '", member.a.value)
	}
	if is_computed {
		hidden_name(f, member)
	}
	node := field_add(p, f, member, false)
	if p.token == .Assign && !p.failed {
		function := f.functions[int(.Static in member.flags)]
		outside := function_begin(p, function)
		p.state += {.In_Field}
		next(p)
		node.b = assign_parse(p)
		if p.cover {
			lexer_fail(p, COVER_WHY)
		}
		function_end(p, outside)
		arguments_check(p, function)
	}
	semicolon(p)
	return is_computed
}

// https://262.ecma-international.org/13.0/#sec-class-definitions-static-semantics-early-errors
@(private="file")
arguments_check :: proc "contextless" (p: ^Parser, function: ^Node) {
	if .Has_Arguments in function.traits {
		lexer_fail(p, "'arguments' is not allowed in class field initializer or static initialization block")
	}
}

// An arrow function has all that the block needs: `this` and `super` of what is around it, and variables of its own.
@(private="file")
static_block_parse :: proc "contextless" (p: ^Parser, f: ^Class_Fields) {
	member := Node{kind = .Property, flags = {.Static}, from = u32(p.start), value = UNDEFINED}
	node := field_add(p, f, &member, false)
	if p.failed {
		return
	}
	outside := function_begin(p, f.functions[1])
	p.state += {.In_Field}
	block := node_new(p, .Function)
	block.traits, block.flags = {.Arrow}, {.Static_Block}
	around := function_begin(p, block)
	next(p)
	awaits := p.awaits
	block.b = body_parse(p, .Close_Brace)
	if p.awaits != awaits {
		lexer_fail(p, "'await' is not allowed in a static initialization block")
	}
	function_end(p, around)
	function_end(p, outside)
	arguments_check(p, f.functions[1])
	expect(p, .Close_Brace)
	node.b = node_new(p, .Call)
	node.b.a = block
}

@(private="file")
fields_end :: proc "contextless" (p: ^Parser, f: ^Class_Fields, class: ^Node) {
	if p.failed || f.functions == {} && f.names.first == nil {
		return
	}
	for function, i in f.functions {
		if function != nil {
			all := f.methods[i]
			if all.first == nil {
				all = f.fields[i]
			} else {
				all.last.next = f.fields[i].first
			}
			function.b = all.first
		}
	}
	class.d = node_new(p, .Class_Private)
	class.d.a, class.d.b, class.d.c = f.functions[0], f.functions[1], f.names.first
	if f.functions[0] != nil {
		class.b.traits += {.Has_Initializer}
	}
}

// Step 10:
// https://262.ecma-international.org/11.0/#sec-runtime-semantics-classdefinitionevaluation
@(private="file")
default_constructor :: proc "contextless" (p: ^Parser, is_derived: bool) -> ^Node {
	node := node_new(p, .Function)
	if is_derived { // constructor(...args) { super(...args); }
		names: [2]^Node
		for &name in names {
			name = node_new(p, .Name)
			name.value = p.vm.names[.Args]
		}
		node.a = node_new(p, .Rest)
		node.a.a = names[0]
		node.b = node_new(p, .Expression)
		node.b.a = node_new(p, .Super_Call)
		node.b.a.b = node_new(p, .Spread)
		node.b.a.b.token = .Super // see call_emit
		node.b.a.b.a = names[1]
	}
	return node
}

// `get`, `set`, `async` or `*` in front of a name, unless it is the name
@(private="file")
accessor_read :: proc "contextless" (p: ^Parser, member: ^Node) -> (traits: bit_set[Code_Flag; u16]) {
	if take(p, .Multiply) {
		return {.Generator}
	}
	if !name_is(p, .Get) && !name_is(p, .Set) && !name_is(p, .Async) {
		return
	}
	ahead := ahead_is(p)
	if name_is(p, .Async) && ahead.newline {
		return
	}
	#partial switch ahead.token {
	case .Open_Paren, .Comma, .Colon, .Close_Brace, .Assign, .Semicolon:
	case:
		if name_is(p, .Async) {
			next(p)
			return {.Async, .Generator} if take(p, .Multiply) else {.Async}
		}
		if ahead.token == .Multiply {
			return
		}
		member.flags += {.Getter if name_is(p, .Get) else .Setter}
		next(p)
	}
	return
}

// https://262.ecma-international.org/11.0/#sec-object-initializer
@(private="file")
key_parse :: proc "contextless" (p: ^Parser, member: ^Node) -> ^Node {
	node := node_new(p, .String)
	node.value = p.value
	#partial switch p.token {
	case .String, .Number:
		node.kind = .String if p.token == .String else .Number
		if p.strict && p.escaped {
			octal_fail(p)
		}
	case .Private_Name:
		node.kind = .Private_Name
	case .Open_Bracket:
		next(p)
		no_in := p.no_in
		p.no_in = false
		member.flags += {.Computed}
		node = assign_parse(p)
		p.no_in = no_in
		if p.token != .Close_Bracket {
			unexpected(p)
		}
	case .Name, .In, .Instance_Of, .Break ..= .Escaped:
	case: unexpected(p)
	}
	next(p)
	return node
}

// -- Expressions --

@(private="file")
expression_parse :: proc "contextless" (p: ^Parser) -> ^Node {
	first := assign_parse(p)
	if p.token != .Comma {
		return first
	}
	node := node_new(p, .Sequence)
	items: List
	list_add(&items, first)
	for take(p, .Comma) {
		list_add(&items, assign_parse(p))
	}
	node.a = items.first
	return node
}

@(private="file")
is_arrow :: proc "contextless" (node: ^Node) -> bool {
	return node.kind == .Function && .Arrow in node.traits && .Parens not_in node.flags
}

@(private)
assign_parse :: proc "contextless" (p: ^Parser) -> ^Node {
	if !nested(p) {
		return node_new(p, .Null)
	}
	cover := p.cover
	p.cover = false
	defer p.cover |= cover
	if p.token == .Yield && .Generator in p.function.traits {
		return yield_parse(p)
	}
	left := binary_parse(p, 1)
	if is_arrow(left) {
		return left
	}
	if p.token == .Question {
		node := node_new(p, .Conditional)
		next(p)
		node.a = left
		no_in := p.no_in
		p.no_in = false
		node.b = assign_parse(p)
		p.no_in = no_in
		expect(p, .Colon)
		node.c = assign_parse(p)
		return node
	}
	if p.token < .Assign || p.token > .Nullish_Assign {
		return left
	}
	node := node_new(p, .Assign)
	node.token = p.token
	if p.token == .Assign && (left.kind == .Object || left.kind == .Array) && .Parens not_in left.flags {
		left = pattern_from(p, left, false)
		p.cover = false
	} else if left.kind == .Name {
		name_check(p, left.value)
	} else if !is_place(left) && (!is_call_place(p, left) || node.token >= .And_Assign) {
		lexer_fail(p, "Invalid left-hand side in assignment")
	}
	next(p)
	node.a = left
	node.b = assign_parse(p)
	return node
}

// https://262.ecma-international.org/11.0/#prod-YieldExpression
@(private="file")
yield_parse :: proc "contextless" (p: ^Parser) -> ^Node {
	node := node_new(p, .Yield)
	if p.escaped {
		unexpected(p)
	}
	next(p)
	p.stops += 1
	if p.newline {
		return node
	}
	#partial switch p.token {
	case .Close_Paren, .Close_Bracket, .Close_Brace, .Comma, .Semicolon, .Colon, .In, .End:
		return node
	case .Multiply:
		next(p)
		node.kind = .Yield_All
	}
	node.a = assign_parse(p)
	return node
}

@(private="file")
is_place :: proc "contextless" (node: ^Node) -> bool {
	return node.kind == .Member || node.kind == .Index || node.kind == .Super_Member || node.kind == .Super_Index
}

// https://262.ecma-international.org/16.0/#sec-static-semantics-assignmenttargettype
@(private="file")
is_call_place :: proc "contextless" (p: ^Parser, node: ^Node) -> bool {
	return !p.strict && node.kind == .Call && (node.b == nil || node.b.kind != .Template_Object)
}

// Turns a literal into the pattern that it turned out to be
// https://262.ecma-international.org/11.0/#sec-destructuring-assignment
// https://262.ecma-international.org/11.0/#sec-destructuring-binding-patterns
@(private="file")
pattern_from :: proc "contextless" (p: ^Parser, node: ^Node, declares: bool) -> ^Node {
	if p.failed {
		return node
	}
	#partial switch node.kind {
	case .Name:
		name_check(p, node.value)
		return node
	case .Member, .Index, .Super_Member, .Super_Index:
		if !declares {
			return node
		}
	case .Assign:
		if node.token == .Assign && .Parens not_in node.flags {
			node.kind = .Default
			node.a = pattern_from(p, node.a, declares)
			return node
		}
	case .Default, .Rest:
		node.a = pattern_from(p, node.a, declares)
		if node.kind == .Rest && (node.a.kind == .Default || .Trailing_Comma in node.flags) {
			break
		}
		return node
	case .Array, .Array_Pattern:
		if .Parens in node.flags {
			break
		}
		node.kind = .Array_Pattern
		before: ^Node
		for item := node.a; item != nil; item = item.next {
			if item.kind == .Spread {
				item.kind = .Rest
			}
			if item.kind == .Rest && item.next != nil {
				lexer_fail(p, "Rest element must be last element")
			}
			if item.kind != .Hole {
				after := item.next
				target := pattern_from(p, item, declares)
				target.next = after
				if before == nil {
					node.a = target
				} else {
					before.next = target
				}
			}
			before = item
		}
		return node
	case .Object, .Object_Pattern:
		if .Parens in node.flags {
			break
		}
		node.kind = .Object_Pattern
		for item := node.a; item != nil; item = item.next {
			if item.kind == .Spread || item.kind == .Rest {
				item.kind = .Rest
				item.a = pattern_from(p, item.a, declares)
				if item.next != nil || .Trailing_Comma in item.flags {
					lexer_fail(p, "Rest element must be last element")
				}
			} else if item.kind == .Items || item.flags & {.Getter, .Setter, .Method} != {} {
				lexer_fail(p, "Invalid destructuring assignment target")
			} else {
				item.b = pattern_from(p, item.b, declares)
			}
		}
		return node
	}
	lexer_fail(p, "Invalid destructuring assignment target")
	return node
}

@(private="file")
strength :: proc "contextless" (p: ^Parser) -> int {
	#partial switch p.token {
	case .Nullish: return 1
	case .Or: return 2
	case .And: return 3
	case .Bit_Or: return 4
	case .Bit_Xor: return 5
	case .Bit_And: return 6
	case .Equal, .Not_Equal, .Strict_Equal, .Strict_Not_Equal: return 7
	case .In: return 0 if p.no_in else 8
	case .Less, .Greater, .Less_Equal, .Greater_Equal, .Instance_Of: return 8
	case .Shift_Left, .Shift_Right, .Shift_Right_Zero: return 9
	case .Add, .Subtract: return 10
	case .Multiply, .Divide, .Remainder: return 11
	case .Power: return 12
	}
	return 0
}

// Operators that bind at least so strongly: precedence climbing
@(private="file")
binary_parse :: proc "contextless" (p: ^Parser, least: int) -> ^Node {
	left: ^Node
	if p.token == .Private_Name { // https://262.ecma-international.org/13.0/#prod-RelationalExpression
		left = node_new(p, .Private_Name)
		left.value = p.value
		next(p)
		if level := strength(p); p.token != .In || level < least || level == 0 {
			unexpected(p)
		}
	} else {
		left = unary_parse(p)
	}
	if is_arrow(left) {
		return left
	}
	for {
		level := strength(p)
		if level < least || level == 0 {
			return left
		}
		node := node_new(p, .Logical if p.token >= .And else .Binary)
		node.token = p.token
		if node.token == .Power && (left.kind == .Unary || left.kind == .Await) && .Parens not_in left.flags {
			lexer_fail(p, "Unary operator used immediately before exponentiation expression")
		}
		next(p)
		node.a = left
		node.b = binary_parse(p, level if node.token == .Power else level + 1)
		if is_arrow(node.b) {
			lexer_fail(p, "Unexpected arrow function")
		}
		// https://262.ecma-international.org/11.0/#sec-binary-logical-operators
		if node.token == .Nullish || node.token == .Or || node.token == .And { // no ?? next to || or && without parentheses
			for side in ([2]^Node{node.a, node.b}) {
				if side.kind == .Logical && .Parens not_in side.flags && (side.token == .Nullish) != (node.token == .Nullish) {
					lexer_fail(p, "Unexpected token '??'")
				}
			}
		}
		left = node
	}
}

@(private="file")
unary_parse :: proc "contextless" (p: ^Parser) -> ^Node {
	is_operator := false
	#partial switch p.token {
	case .Not, .Bit_Not, .Add, .Subtract, .Typeof, .Void, .Delete, .Plus_Plus, .Minus_Minus: is_operator = true
	case .Await: is_operator = .Async in p.function.traits
	}
	if !is_operator {
		node := postfix_parse(p, primary_parse(p))
		if (p.token == .Plus_Plus || p.token == .Minus_Minus) && !p.newline && !is_arrow(node) {
			update := node_new(p, .Update)
			update.token, update.a = p.token, node
			if node.kind != .Name && !is_place(node) && !is_call_place(p, node) {
				lexer_fail(p, "Invalid left-hand side expression in postfix operation")
			} else if node.kind == .Name {
				name_check(p, node.value)
			}
			next(p)
			return update
		}
		return node
	}
	if !nested(p) {
		return node_new(p, .Null)
	}
	if p.token == .Await {
		node := node_new(p, .Await)
		if p.escaped {
			unexpected(p)
		}
		next(p)
		p.stops += 1
		node.a = unary_parse(p)
		return node
	}
	node := node_new(p, .Unary)
	node.token = p.token
	next(p)
	p.called_at = p.start + 1 // !function () {}()
	node.a = unary_parse(p)
	if node.token == .Plus_Plus || node.token == .Minus_Minus {
		node.kind = .Update
		node.flags += {.Prefix}
		if node.a.kind != .Name && !is_place(node.a) && !is_call_place(p, node.a) {
			lexer_fail(p, "Invalid left-hand side expression in prefix operation")
		} else if node.a.kind == .Name {
			name_check(p, node.a.value)
		}
	}
	if target := node.a.a if node.a.kind == .Optional_Chain else node.a; node.token == .Delete && has_private_name(target) {
		lexer_fail(p, "Private fields can not be deleted")
	}
	if node.token == .Delete && node.a.kind == .Name && p.strict {
		lexer_fail(p, "Delete of an unqualified identifier in strict mode.")
	}
	return node
}

@(private="file")
arguments_parse :: proc "contextless" (p: ^Parser) -> ^Node {
	no_in := p.no_in
	p.no_in = false
	expect(p, .Open_Paren)
	items: List
	for p.token != .Close_Paren && !p.failed {
		list_add(&items, spread_parse(p))
		if !take(p, .Comma) {
			break
		}
		if p.token == .Close_Paren && items.last.kind == .Spread {
			items.last.flags += {.Trailing_Comma}
		}
	}
	expect(p, .Close_Paren)
	p.no_in = no_in
	return items.first
}

@(private="file")
spread_parse :: proc "contextless" (p: ^Parser) -> ^Node {
	if p.token != .Dots {
		return assign_parse(p)
	}
	node := node_new(p, .Spread)
	next(p)
	node.a = assign_parse(p)
	return node
}

// What follows a value: members, calls, and chains of them that may end early
// https://262.ecma-international.org/11.0/#sec-left-hand-side-expressions
@(private="file")
postfix_parse :: proc "contextless" (p: ^Parser, first: ^Node) -> ^Node {
	node := first
	if is_arrow(node) {
		return node
	}
	optional := false
	called_at := p.called_at
	loop: for !p.failed {
		is_optional := false
		if p.token == .Optional_Dot {
			next(p)
			optional, is_optional = true, true
		}
		link: ^Node
		#partial switch p.token {
		case .Open_Paren:
			// The parameters of an async arrow function look like arguments until the arrow comes.
			may_be_params := node == first && node.kind == .Name && node.value == p.vm.names[.Async] && .Parens not_in node.flags && !p.newline && !is_optional
			cover, stops, awaits := p.cover, p.stops, p.awaits
			link = node_new(p, .Call)
			link.from = node.from
			_, has_vars := eval_find(p, first.from)
			vars := int(may_be_params && has_vars)
			p.withs += vars
			link.b = arguments_parse(p)
			p.withs -= vars
			if node.kind == .Name && node.value == p.vm.names[.Eval] && !is_optional {
				eval_note(p, link)
			}
			if may_be_params && p.token == .Arrow && !p.newline {
				params := node_new(p, .Array)
				params.a = link.b
				params = pattern_from(p, params, true)
				stops_check(p, stops)
				if p.awaits != awaits {
					lexer_fail(p, "'await' is not allowed in the parameters of an async function")
				}
				p.cover, p.called_at = cover, called_at
				return arrow_parse(p, params.a, first.from, {.Async})
			}
		case .Open_Bracket:
			link = index_parse(p)
		case .Dot:
			if is_optional {
				unexpected(p)
			}
			next(p)
			link = member_parse(p)
		case .Template:
			if optional {
				lexer_fail(p, "Invalid tagged template on optional chain")
				break loop
			}
			link = tagged_parse(p)
		case:
			if !is_optional {
				break loop
			}
			link = member_parse(p)
		}
		link.a = node
		if is_optional {
			link.flags += {.Optional}
		}
		node = link
	}
	if optional {
		chain := node_new(p, .Optional_Chain)
		chain.a = node
		return chain
	}
	return node
}

// a.#b
@(private)
has_private_name :: proc "contextless" (n: ^Node) -> bool {
	return n != nil && n.kind == .Index && n.b != nil && n.b.kind == .Private_Name
}

@(private="file")
member_parse :: proc "contextless" (p: ^Parser) -> ^Node {
	if p.token == .Private_Name {
		node := node_new(p, .Index)
		node.b = node_new(p, .Private_Name)
		node.b.value = p.value
		next(p)
		return node
	}
	node := node_new(p, .Member)
	if p.token != .Name && p.token != .In && p.token != .Instance_Of && p.token < .Break {
		unexpected(p)
	}
	node.value = p.value
	next(p)
	return node
}

@(private="file")
index_parse :: proc "contextless" (p: ^Parser) -> ^Node {
	node := node_new(p, .Index)
	no_in := p.no_in
	p.no_in = false
	next(p)
	node.b = expression_parse(p)
	p.no_in = no_in
	expect(p, .Close_Bracket)
	return node
}

@(private="file")
new_parse :: proc "contextless" (p: ^Parser) -> ^Node {
	node := node_new(p, .New)
	if !nested(p) {
		return node
	}
	next(p)
	if take(p, .Dot) {
		if !name_is(p, .Target) || .In_Function not_in p.state {
			unexpected(p)
		}
		next(p)
		node.kind = .New_Target
		return node
	}
	class := new_parse(p) if p.token == .New else primary_parse(p)
	if class.kind == .Import_Call {
		lexer_fail(p, "Cannot use new with import")
	}
	loop: for !p.failed {
		link: ^Node
		#partial switch p.token {
		case .Dot:
			next(p)
			link = member_parse(p)
		case .Open_Bracket: link = index_parse(p)
		case .Template:     link = tagged_parse(p)
		case .Optional_Dot:
			lexer_fail(p, "Invalid optional chain from new expression")
			break loop
		case: break loop
		}
		link.a = class
		class = link
	}
	node.a = class
	if p.token == .Open_Paren {
		node.b = arguments_parse(p)
	}
	return node
}

@(private="file")
primary_parse :: proc "contextless" (p: ^Parser) -> ^Node {
	node := node_new(p, .None)
	if !nested(p) { // Whatever is inside of something, the way to it leads through here or statement_parse.
		return node
	}
	node.value = p.value
	#partial switch p.token {
	case .Name, .Let, .Await, .Yield:
		return name_parse(p, node)
	case .Number:
		node.kind = .Number
		if p.strict && p.escaped {
			octal_fail(p)
		}
	case .String:
		node.kind = .String
		if p.strict && p.escaped {
			octal_fail(p)
		}
	case .This:  node.kind = .This
	case .Null:  node.kind = .Null
	case .True:  node.kind = .True
	case .False: node.kind = .False
	case .Template:
		node.kind = .Template
		node.a, _ = template_parse(p, false)
		return node
	case .Divide, .Divide_Assign:
		pattern_parse(p, node)
	case .Function:
		return function_parse(p, false, {}, node.from)
	case .Class:
		return class_parse(p)
	case .New:
		return new_parse(p)
	case .Super:
		super_parse(p, node)
		return node
	case .Open_Paren:
		return group_parse(p)
	case .Open_Bracket, .Open_Brace: literal_parse(p, node)
	case .Import:
		import_call_parse(p, node)
		return node
	case: unexpected(p)
	}
	next(p)
	return node
}

// https://262.ecma-international.org/16.0/#prod-ImportCall https://262.ecma-international.org/16.0/#prod-ImportMeta
// https://tc39.es/proposal-defer-import-eval/#prod-ImportCall https://tc39.es/proposal-source-phase-imports/#prod-ImportCall
@(private="file")
import_call_parse :: #force_no_inline proc "contextless" (p: ^Parser, node: ^Node) {
	if p.escaped {
		unexpected(p)
	}
	next(p)
	if has_dot := take(p, .Dot); has_dot && (name_is(p, .Defer) || name_is(p, .Source)) {
		node.flags += {.Deferred if name_is(p, .Defer) else .Source_Phase}
		next(p)
	} else if has_dot {
		if !name_is(p, .Meta) {
			unexpected(p)
		} else if p.goal != .Module && !p.is_module {
			lexer_fail(p, "Cannot use 'import.meta' outside a module")
		}
		next(p)
		node.kind = .Import_Meta
		return
	}
	node.kind = .Import_Call
	no_in := p.no_in
	p.no_in = false
	expect(p, .Open_Paren)
	node.a = assign_parse(p)
	if take(p, .Comma) && p.token != .Close_Paren {
		node.b = assign_parse(p)
		take(p, .Comma)
	}
	expect(p, .Close_Paren)
	p.no_in = no_in
}

// Up to the last bracket. It is no part of `primary_parse`, which has functions in each other on the stack.
@(private="file")
literal_parse :: #force_no_inline proc "contextless" (p: ^Parser, node: ^Node) {
	no_in := p.no_in
	p.no_in = false
	node.kind = .Array if p.token == .Open_Bracket else .Object
	next(p)
	items: List
	run := run_begin(p, nil, true)
	if node.kind == .Array {
		for p.token != .Close_Bracket && !p.failed {
			if p.token == .Comma {
				run_add(p, &items, &run, node_new(p, .Hole))
				next(p)
				continue
			}
			item := spread_parse(p)
			if item.kind == .Spread && p.token == .Comma {
				item.flags += {.Trailing_Comma}
			}
			run_add(p, &items, &run, item) // It can be gone after that.
			if p.token != .Close_Bracket {
				expect(p, .Comma)
			}
		}
	} else {
		has_proto := false
		for p.token != .Close_Brace && !p.failed {
			item := property_parse(p)
			if item.kind == .Property && item.flags == {} && item.a.value == p.vm.names[.Proto] {
				p.cover |= has_proto // It is no mistake in a pattern.
				has_proto = true
			}
			if item.kind == .Spread && p.token == .Comma {
				item.flags += {.Trailing_Comma}
			}
			run_add(p, &items, &run, item)
			if p.token != .Close_Brace {
				expect(p, .Comma)
			}
		}
	}
	run_end(p, &items, &run, node)
	node.a = items.first
	p.no_in = no_in
}

// The next three are no part of `primary_parse` for the same reason as `literal_parse`.
@(private="file")
name_parse :: #force_no_inline proc "contextless" (p: ^Parser, node: ^Node) -> ^Node {
	if !is_name(p) {
		unexpected(p)
	}
	if p.token == .Name && p.value == p.vm.names[.Async] {
		ahead := ahead_is(p)
		if p.escaped {
			node.flags += {.Parens} // so it is only a name
		} else if !ahead.newline && ahead.token == .Function {
			next(p)
			return function_parse(p, false, {.Async}, node.from)
		} else if !ahead.newline && (ahead.token == .Name || ahead.token >= .Break) {
			next(&ahead)
			if ahead.token == .Arrow && !ahead.newline { // async x => ...
				next(p)
				node.kind, node.value = .Name, p.value
				if p.token == .Await || !is_name(p) {
					unexpected(p)
				}
				next(p)
				return arrow_parse(p, node, node.from, {.Async})
			}
		}
	}
	node.kind = .Name
	next(p)
	if p.token == .Arrow && !p.newline {
		return arrow_parse(p, node, node.from)
	}
	if node.value == p.vm.names[.Arguments] {
		p.function.traits += {.Has_Arguments}
	}
	return node
}

@(private="file")
pattern_parse :: #force_no_inline proc "contextless" (p: ^Parser, node: ^Node) {
	regexp_read(p)
	node.kind = .Regexp
	node.value = p.value
	node.b = node_new(p, .String)
	if s := string_new(p.vm, p.flags); s != nil && !p.failed {
		node.b.value = string_value(s)
		if why := regexp_mistake(p.vm, as_string(node.value), s) if !p.is_known else ""; why != "" {
			lexer_fail(p, why)
		}
	}
}

@(private="file")
super_parse :: #force_no_inline proc "contextless" (p: ^Parser, node: ^Node) {
	if .In_Method not_in p.state {
		lexer_fail(p, "'super' keyword unexpected here")
	}
	next(p)
	#partial switch p.token {
	case .Open_Paren:
		node.kind = .Super_Call
		p.supers += 1
		node.b = arguments_parse(p)
	case .Dot:
		next(p)
		if p.token == .Private_Name {
			unexpected(p)
		}
		node.kind = .Super_Member
		node.value = member_parse(p).value
	case .Open_Bracket:
		node.kind = .Super_Index
		node.b = index_parse(p).b
	case: unexpected(p)
	}
}

/*
Pages carry their data as literals, of up to a few MiB, whose tree would be 20 to 30 times as large. So constants that
follow each other in one are put together as Values as soon as there are some.
*/
@(private="file")
Run :: struct {
	before:   ^Node, // the item in front of it
	mark:     Tree_Mark,
	size:     uint, // Values that were not put together yet
	all:      uint, // and those that were
	has_some: bool, // that are no Array or Object, which could still turn out to be a pattern
	had_some: bool,
	is_alone: bool, // there was nothing but constants so far
}

@(private="file")
run_begin :: proc "contextless" (p: ^Parser, before: ^Node, is_alone: bool) -> Run {
	return {before = before, mark = {p.chunk, p.chunk_used}, is_alone = is_alone}
}

@(private="file")
run_add :: proc "contextless" (p: ^Parser, items: ^List, run: ^Run, item: ^Node) {
	AT_ONCE :: 64 // our choice
	list_add(items, item)
	size, is_some := constant_size(p, item)
	if size == 0 {
		run^ = run_begin(p, item, false)
		return
	}
	run.size += size
	run.has_some |= is_some
	if run.size >= AT_ONCE && run.has_some {
		run_close(p, items, run)
	}
}

@(private="file")
run_end :: proc "contextless" (p: ^Parser, items: ^List, run: ^Run, node: ^Node) {
	LEAST :: 12 // our choice: less than that is about as small as instructions
	if run.size >= LEAST && run.has_some {
		run_close(p, items, run)
	}
	if run.is_alone && !p.failed {
		node.constant = (2 + run.all + run.size) << 1 | uint(run.has_some || run.had_some)
	}
}

// How many Values it takes, or 0 if it is not constant
@(private="file")
constant_size :: proc "contextless" (p: ^Parser, node: ^Node) -> (size: uint, is_some: bool) {
	#partial switch node.kind {
	case .Number, .String, .Null, .True, .False: return 1, true
	case .Unary:
		is_constant := (node.token == .Subtract || node.token == .Not || node.token == .Void) && node.a.kind == .Number && is_number(node.a.value)
		return uint(is_constant), is_constant
	case .Array, .Object: return node.constant >> 1, node.constant & 1 != 0
	case .Property:
		if node.flags != {} || node.a.value == p.vm.names[.Proto] {
			return 0, false
		}
		size, is_some = constant_size(p, node.b)
		return size + 1 if size > 0 else 0, is_some
	}
	return 0, false
}

@(private="file")
run_close :: proc "contextless" (p: ^Parser, items: ^List, run: ^Run) {
	if p.failed {
		return
	}
	values := (^Values)(block_new(p.vm, .Values, size_of(Values) + int(run.size) * size_of(Value)))
	if values == nil {
		lexer_fail(p, "")
		return
	}
	first := items.first if run.before == nil else run.before.next
	for item := first; item != nil; item = item.next {
		constant_put(p, values, item)
		values.items += 1
	}
	burn(p.vm, int(run.size) >> 3)
	tree_cut(p, run.mark)
	node := node_new(p, .Items)
	node.values = values
	if run.before == nil {
		items.first = node
	} else {
		run.before.next = node
	}
	items.last = node
	run^ = {before = node, mark = {p.chunk, p.chunk_used}, all = run.all + run.size, had_some = true, is_alone = run.is_alone}
}

@(private)
values_free :: proc "contextless" (vm: ^VM, values: ^Values) {
	raw_free(vm, rawptr(uintptr(values) + size_of(Header)))
}

// It goes as deep as the literal, which was read already.
@(private="file")
constant_put :: proc "contextless" (p: ^Parser, to: ^Values, node: ^Node) {
	put :: #force_inline proc "contextless" (to: ^Values, value: Value) {
		to.count += 1
		values_of(to)[to.count - 1] = value
	}
	#partial switch node.kind {
	case .Number, .String: put(to, node.value)
	case .Null: put(to, NULL)
	case .True: put(to, TRUE)
	case .False: put(to, FALSE)
	case .Unary:
		number := as_number(node.a.value)
		#partial switch node.token {
		case .Subtract: put(to, number_value(-number))
		case .Not: put(to, TRUE if number == 0 else FALSE)
		case: put(to, UNDEFINED)
		}
	case .Property:
		key, ok := to_key(p.vm, node.a.value)
		if !ok {
			lexer_fail(p, "")
		}
		put(to, key)
		constant_put(p, to, node.b)
	case .Items:
		count := node.values.count
		copy(([^]Value)(uintptr(to) + size_of(Values))[to.count:to.count + count], values_of(node.values))
		to.count += count
		values_free(p.vm, node.values)
		node.values = nil
	case .Array, .Object:
		put(to, ARRAY_BEGINS if node.kind == .Array else OBJECT_BEGINS)
		at := to.count
		put(to, UNDEFINED)
		count := u32(0)
		for item := node.a; item != nil; item = item.next {
			count += item.values.items if item.kind == .Items else 1
			constant_put(p, to, item)
		}
		values_of(to)[at] = int_value(i32(count))
	}
}

// https://262.ecma-international.org/11.0/#sec-object-initializer
@(private="file")
property_parse :: proc "contextless" (p: ^Parser) -> ^Node {
	if p.token == .Dots {
		return spread_parse(p)
	}
	member := node_new(p, .Property)
	traits := accessor_read(p, member)
	awaits := p.awaits
	may_be_short := is_name(p) && traits == {}
	if p.token == .Private_Name {
		unexpected(p)
	}
	member.a = key_parse(p, member)
	if p.token == .Colon || p.token == .Open_Paren {
		p.awaits = awaits // It was no name of a variable.
	}
	if member.flags & {.Getter, .Setter} != {} {
		member.b = method_parse(p, {}, member)
		return member
	}
	if traits != {} && p.token != .Open_Paren {
		unexpected(p)
	}
	#partial switch p.token {
	case .Open_Paren:
		member.flags += {.Method}
		member.b = method_parse(p, traits, member)
	case .Colon:
		next(p)
		member.b = assign_parse(p)
	case:
		if !may_be_short {
			unexpected(p)
		}
		name := node_new(p, .Name)
		name.value = member.a.value
		member.b = name
		member.flags += {.Short}
		if name.value == p.vm.names[.Arguments] {
			p.function.traits += {.Has_Arguments}
		}
		// https://262.ecma-international.org/11.0/#sec-object-initializer-static-semantics-early-errors
		if p.token == .Assign { // only in a pattern
			next(p)
			target := node_new(p, .Default)
			target.a, target.b = name, assign_parse(p)
			member.b = target
			p.cover = true
		}
	}
	return member
}

// An expression in parentheses, or the parameters of an arrow function
// https://262.ecma-international.org/11.0/#sec-grouping-operator
@(private="file")
group_parse :: proc "contextless" (p: ^Parser) -> ^Node {
	cover, no_in := p.cover, p.no_in
	p.cover, p.no_in = false, false
	stops, from, called_at := p.stops, u32(p.start), p.called_at
	next(p)
	p.called_at = p.start + 1
	_, has_vars := eval_find(p, from)
	p.withs += int(has_vars)
	items: List
	only_params := false
	for p.token != .Close_Paren && !p.failed {
		if p.token == .Dots {
			rest := node_new(p, .Rest)
			next(p)
			rest.a = binding_parse(p)
			list_add(&items, rest)
			only_params = true
			break
		}
		list_add(&items, assign_parse(p))
		if !take(p, .Comma) {
			break
		}
		only_params = p.token == .Close_Paren
	}
	only_params |= items.first == nil
	expect(p, .Close_Paren)
	p.withs -= int(has_vars)
	p.no_in = no_in
	if p.token == .Arrow && !p.newline {
		params := node_new(p, .Array)
		params.a = items.first
		params = pattern_from(p, params, true)
		stops_check(p, stops)
		p.cover = cover
		p.called_at = called_at
		return arrow_parse(p, params.a, from)
	}
	p.cover |= cover
	if only_params {
		unexpected(p)
		return node_new(p, .Null)
	}
	node := items.first
	if node.next != nil {
		node = node_new(p, .Sequence)
		node.a = items.first
	}
	node.flags += {.Parens}
	return node
}

// A call of what is in front, with the strings as an object and all that is between them
// https://262.ecma-international.org/11.0/#sec-tagged-templates
@(private="file")
tagged_parse :: proc "contextless" (p: ^Parser) -> ^Node {
	call := node_new(p, .Call)
	call.b = node_new(p, .Template_Object)
	call.b.a, call.b.next = template_parse(p, true)
	return call
}

// All parts in turn, or the strings by themselves
@(private="file")
template_parse :: proc "contextless" (p: ^Parser, tagged: bool) -> (first, values: ^Node) {
	parts, between: List
	no_in := p.no_in
	p.no_in = false
	for !p.failed {
		part := node_new(p, .String)
		part.value = p.value
		list_add(&parts, part)
		if tagged {
			part.a = node_new(p, .String)
			part.a.value = template_raw(p)
		} else if p.value == UNDEFINED {
			lexer_fail(p, "Invalid escape sequence in template")
		}
		if p.last {
			break
		}
		next(p)
		list_add(&between if tagged else &parts, expression_parse(p))
		if p.token != .Close_Brace {
			unexpected(p)
		}
		template_read(p)
	}
	p.no_in = no_in
	next(p)
	return parts.first, between.first
}

// -- Modules --

/*
An `import` or `export`, which is only one outside of all others. What it says goes to the lists of the parser, and what it declares is
a statement as any other: `export default` followed by a value is a constant whose name no script can have.
https://262.ecma-international.org/16.0/#sec-imports
https://262.ecma-international.org/16.0/#sec-exports
*/
@(private="file")
module_item_parse :: #force_no_inline proc "contextless" (p: ^Parser) -> ^Node {
	node := import_parse(p) if p.token == .Import else export_parse(p)
	if p.cover {
		lexer_fail(p, COVER_WHY)
	}
	return node
}

// How a request or an `import()` with these flags asks for its module
@(private)
import_phase :: proc "contextless" (flags: bit_set[Node_Flag; u32]) -> Import_Phase {
	return .Defer if .Deferred in flags else .Source if .Source_Phase in flags else .Evaluation
}

// What a request with these flags wants its module to be
@(private)
import_type :: proc "contextless" (flags: bit_set[Node_Flag; u32]) -> Module_Type {
	return .Css if .Css_Type in flags else .Text if .Text_Type in flags else .Other if .Other_Type in flags else .Script
}

// What is in the braces behind `with`. Only `type` is known, so nothing can be there twice.
// https://262.ecma-international.org/16.0/#prod-WithClause
@(private="file")
attributes_parse :: proc "contextless" (p: ^Parser) -> (flags: bit_set[Node_Flag; u32]) {
	expect(p, .Open_Brace)
	for p.token != .Close_Brace && !p.failed {
		buffer: [8]u8
		name := module_name_parse(p)
		if p.failed {
			break
		}
		if flags != {} || !is_string(name) || as_string(name).length != 4 || key_text(name, buffer[:]) != "type" {
			lexer_fail(p, "This import attribute is not supported")
		}
		expect(p, .Colon)
		if p.token != .String {
			unexpected(p)
			break
		}
		if p.escaped {
			octal_fail(p)
		}
		type, ok := module_type_of(as_string(p.value))
		if !ok {
			lexer_fail(p, "This type of a module is not supported")
		}
		flags = {.Css_Type} if type == .Css else {.Text_Type} if type == .Text else {.Other_Type}
		next(p)
		if !take(p, .Comma) {
			break
		}
	}
	expect(p, .Close_Brace)
	return
}

// Which of the others `from "..."` means. The same text always means the same one, but each phase and type of it is a request of its own.
// https://262.ecma-international.org/16.0/#sec-static-semantics-modulerequests
@(private="file")
request_parse :: proc "contextless" (p: ^Parser, flags: bit_set[Node_Flag; u32] = {}) -> (index: uint) {
	if p.token != .String {
		unexpected(p)
		return
	}
	if p.escaped {
		octal_fail(p)
	}
	node := node_new(p, .Module_Request)
	s := string_atom(p.vm, as_string(p.value))
	if s == nil {
		lexer_fail(p, "")
		return
	}
	node.value, node.flags = string_value(s), flags
	next(p)
	if take(p, .With) {
		node.flags += attributes_parse(p)
	}
	for r := p.requests.first; r != nil; r = r.next {
		if r.value == node.value && r.flags == node.flags {
			return
		}
		index += 1
	}
	if !burn(p.vm, int(index) >> 3) {
		lexer_fail(p, "")
	}
	list_add(&p.requests, node)
	return
}

@(private="file")
from_parse :: proc "contextless" (p: ^Parser, flags: bit_set[Node_Flag; u32] = {}) -> uint {
	if !name_is(p, .From) {
		unexpected(p)
	}
	next(p)
	return request_parse(p, flags)
}

// What is imported or exported is called by any name, also a reserved one, or by a string.
// https://262.ecma-international.org/16.0/#prod-ModuleExportName
@(private="file")
module_name_parse :: proc "contextless" (p: ^Parser) -> (name: Value) {
	#partial switch p.token {
	case .String:
		if p.escaped {
			octal_fail(p)
		}
		if s := as_string(p.value); .Wide in s.flags {
			for i := 0; i < int(s.length); i += 1 {
				c := unit_at(s, i)
				if c & 0xFC00 == 0xD800 && i + 1 < int(s.length) && unit_at(s, i + 1) & 0xFC00 == 0xDC00 {
					i += 1
				} else if c & 0xF800 == 0xD800 {
					lexer_fail(p, "Invalid module export name: contains unpaired surrogate character")
					return
				}
			}
		}
	case .Name, .In, .Instance_Of, .Break ..= .Escaped:
	case:
		unexpected(p)
		return
	}
	ok: bool
	if name, ok = to_key(p.vm, p.value); !ok {
		lexer_fail(p, "")
	}
	next(p)
	return
}

// `name` is what it is called there.
@(private="file")
import_add :: proc "contextless" (p: ^Parser, first: ^^Node, name: Value) {
	node := node_new(p, .Module_Import)
	node.value = name
	if !is_name(p) {
		unexpected(p)
	}
	node.a = binding_parse(p)
	list_add(&p.imports, node)
	if first^ == nil {
		first^ = node
	}
}

@(private="file")
import_parse :: proc "contextless" (p: ^Parser) -> ^Node {
	#partial switch ahead_is(p).token {
	case .Open_Paren, .Dot: return statement_parse(p)
	}
	node := node_new(p, .Empty)
	next(p)
	if p.token == .String {
		request_parse(p)
		semicolon(p)
		return node
	}
	first: ^Node
	flags: bit_set[Node_Flag; u32]
	has_more := true
	if name_is(p, .Defer) && ahead_is(p).token == .Multiply { // Otherwise it is a name like others.
		next(p)
		flags = {.Deferred}
	} else if is_name(p) {
		is_source := name_is(p, .Source)
		import_add(p, &first, p.vm.names[.Default])
		// Behind `source` there is another name, unless it is one itself: `import source from "..."`.
		// https://tc39.es/proposal-source-phase-imports/#prod-ImportDeclaration
		if is_source && is_name(p) && (!name_is(p, .From) || ahead_is(p).token == .Name) {
			flags = {.Source_Phase}
			first.value, first.a = HOLE, binding_parse(p)
			has_more = false
		} else {
			has_more = take(p, .Comma)
		}
	}
	if has_more && take(p, .Multiply) {
		if !name_is(p, .As) {
			unexpected(p)
		}
		next(p)
		import_add(p, &first, HOLE)
	} else if has_more {
		expect(p, .Open_Brace)
		for p.token != .Close_Brace && !p.failed {
			ahead := ahead_is(p)
			if ahead.token == .Name && !ahead.escaped && ahead.value == p.vm.names[.As] {
				from := u32(p.start)
				name := module_name_parse(p)
				next(p)
				import_add(p, &first, name)
				p.imports.last.from = from
			} else {
				import_add(p, &first, p.value)
			}
			if p.token != .Close_Brace {
				expect(p, .Comma)
			}
		}
		expect(p, .Close_Brace)
	}
	request := from_parse(p, flags)
	for n := first; n != nil; n = n.next {
		n.to = request
	}
	semicolon(p)
	return node
}

// `from` is where an error is.
@(private="file")
export_add :: proc "contextless" (p: ^Parser, name, value: Value, from: u32) -> ^Node {
	node := node_new(p, .Module_Export)
	node.value, node.from = name, from
	node.a = node_new(p, .Name)
	node.a.value = value
	list_add(&p.exports, node)
	return node
}

// All names in what is declared
@(private="file")
export_target :: proc "contextless" (p: ^Parser, target: ^Node) {
	#partial switch target.kind {
	case .Name: export_add(p, target.value, target.value, target.from)
	case .Default, .Rest: export_target(p, target.a)
	case .Property: export_target(p, target.b)
	case .Object_Pattern, .Array_Pattern:
		for item := target.a; item != nil && !p.failed; item = item.next {
			export_target(p, item)
		}
	}
}

@(private="file")
export_parse :: proc "contextless" (p: ^Parser) -> (node: ^Node) {
	next(p)
	from := u32(p.start)
	#partial switch p.token {
	case .Multiply:
		node = node_new(p, .Empty)
		next(p)
		each := export_add(p, HOLE, HOLE, from)
		if name_is(p, .As) {
			next(p)
			each.from = u32(p.start)
			each.value = module_name_parse(p)
		}
		each.to = 1 + from_parse(p)
		semicolon(p)
	case .Open_Brace:
		node = node_new(p, .Empty)
		next(p)
		first, wrong: ^Node // names that cannot be those of a variable
		for p.token != .Close_Brace && !p.failed {
			at := u32(p.start)
			is_right := p.token != .String && is_name(p)
			name := module_name_parse(p)
			value := name
			if name_is(p, .As) {
				next(p)
				name = module_name_parse(p)
			}
			each := export_add(p, name, value, at)
			first = each if first == nil else first
			wrong = each if wrong == nil && !is_right else wrong
			if p.token != .Close_Brace {
				expect(p, .Comma)
			}
		}
		expect(p, .Close_Brace)
		if name_is(p, .From) {
			request := 1 + from_parse(p)
			for n := first; n != nil; n = n.next {
				n.to = request
			}
		} else if wrong != nil && !p.failed {
			lexer_fail(p, "Only variables can be exported without 'from'")
			p.why_at = int(wrong.from)
		}
		semicolon(p)
	case .Default:
		next(p)
		name := p.vm.names[.Default_Export]
		is_async := p.token == .Name && what_follows(p) == .Function
		#partial switch p.token {
		case .Function, .Name:
			if p.token == .Function || is_async {
				at := u32(p.start)
				if is_async {
					next(p)
				}
				node = function_parse(p, true, {.Async} if is_async else {}, at)
			}
		case .Class:
			node = class_parse(p)
			node.flags += {.Statement}
		}
		if node != nil {
			if node.value == UNDEFINED {
				node.value = name
			}
			name = node.value
		} else {
			node = node_new(p, .Declare)
			node.token = .Const
			node.a = node_new(p, .Declarator)
			node.a.a = node_new(p, .Name)
			node.a.a.value = name
			node.a.b = assign_parse(p)
			semicolon(p)
		}
		export_add(p, p.vm.names[.Default], name, from)
	case .Var, .Const, .Let, .Function, .Class, .Name:
		if p.token == .Name && what_follows(p) != .Function {
			unexpected(p)
		}
		node = statement_parse(p)
		if node.kind == .Declare {
			for d := node.a; d != nil && !p.failed; d = d.next {
				export_target(p, d.a)
			}
		} else {
			export_add(p, node.value, node.value, node.from)
		}
	case:
		unexpected(p)
		node = node_new(p, .Empty)
	}
	return
}

/*
Checks what the lists say together, and puts it into the Module. What it imports is outside of its function, like what is around the
text of an `eval`.
https://262.ecma-international.org/16.0/#sec-module-semantics-static-semantics-early-errors
https://262.ecma-international.org/16.0/#sec-parsemodule
*/
@(private="file")
module_finish :: #force_no_inline proc "contextless" (p: ^Parser, program: ^Node) {
	length :: proc "contextless" (list: List) -> (count: int) {
		for n := list.first; n != nil; n = n.next {
			count += 1
		}
		return
	}
	vm, m := p.vm, p.module
	m.has_await = p.stops > 0
	requests, imports, exports := length(p.requests), length(p.imports), length(p.exports)
	m.requests, m.imports, m.exports = raw_new(vm, Requested, requests), raw_new(vm, Imported, imports), raw_new(vm, Exported, exports)
	m.stars = raw_new(vm, u32, exports)
	names := raw_new(vm, Local, imports)
	if m.requests == nil || m.imports == nil || m.exports == nil || m.stars == nil || names == nil || !burn(vm, requests + imports + exports) {
		lexer_fail(p, "")
		return
	}
	p.names = names[:imports]
	for n := p.requests.first; n != nil; n = n.next {
		m.requests[m.request_count] = {specifier = n.value, at = n.from, phase = import_phase(n.flags), type = import_type(n.flags)}
		m.request_count += 1
		m.has_deferred ||= .Deferred in n.flags
	}

	lexical, vars: Name_Set
	imported: Name_Map
	for n := p.imports.first; n != nil && !p.failed; n = n.next {
		block_name_add(p, &lexical, n.a.value, n.a.from, true)
		at := name_add(vm, &imported, n.a.value)
		if at == nil {
			lexer_fail(p, "")
			break
		}
		at^ = int(m.import_count)
		names[m.import_count] = {name = n.a.value, slot = i32(m.import_count), kind = .Const}
		m.imports[m.import_count] = {n.value, u32(n.to), n.from}
		m.import_count += 1
	}
	block_names_add(p, &lexical, program.b, true, true)
	for name := program.c; name != nil && !p.failed; name = name.next {
		if _, has := set_has(vm, &vars, name.value); !has && !set_add(vm, &vars, name.value) {
			lexer_fail(p, "")
		}
	}
	for n := p.exports.first; n != nil && !p.failed; n = n.next {
		if n.value == HOLE {
			m.stars[m.star_count] = u32(n.to) - 1
			m.star_count += 1
			continue
		}
		at := name_add(vm, &m.index, n.value)
		if at == nil {
			lexer_fail(p, "")
			break
		}
		if at^ >= 0 {
			lexer_fail(p, "Duplicate export of '", n.value)
			p.why_at = int(n.from)
			break
		}
		at^ = int(m.export_count)
		each := Exported{name = n.value, from = n.a.value, request = u32(n.to) - 1 if n.to != 0 else OWN}
		each.at = n.from
		if n.to == 0 {
			_, is_lexical := set_has(vm, &lexical, n.a.value)
			_, is_var := set_has(vm, &vars, n.a.value)
			if !is_lexical && !is_var {
				lexer_fail(p, "Export is not defined in module: '", n.a.value)
				p.why_at = int(n.from)
			} else if from := name_at(vm, &imported, n.a.value); from != nil { // It goes on from there.
				each.from, each.request = m.imports[from^].name, m.imports[from^].request
			}
		}
		m.exports[m.export_count] = each
		m.export_count += 1
	}
	names_free(vm, &vars.more)
	names_free(vm, &imported)
	if m.export_count <= FEW_NAMES {
		names_free(vm, &m.index)
	}
	vars_check(p, nil, &lexical)
}
