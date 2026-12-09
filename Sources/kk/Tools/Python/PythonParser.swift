import Foundation

/// Recursive-descent Python 3 parser producing `PyStmt` and `PyExpr` AST nodes.
struct PythonParser {
    private let tokens: [PyToken]
    private var pos = 0

    init(tokens: [PyToken]) {
        self.tokens = tokens
    }

    static func parse(_ source: String) throws -> [PyStmt] {
        var lexer = PythonLexer(source)
        let tokens = try lexer.tokenize()
        var parser = PythonParser(tokens: tokens)
        return try parser.parseModule()
    }

    static func parseExpression(_ source: String) throws -> PyExpr {
        var lexer = PythonLexer(source)
        let tokens = try lexer.tokenize()
        var parser = PythonParser(tokens: tokens)
        parser.skipNewlines()
        let expr = try parser.parseTestList()
        parser.skipNewlines()
        if !parser.isAtEnd {
            throw PySyntaxError(message: "unexpected token after expression", line: parser.current.line)
        }
        return expr
    }

    private var current: PyToken {
        pos < tokens.count ? tokens[pos] : PyToken(kind: .eof, line: tokens.last?.line ?? 1)
    }

    private func peek(_ offset: Int = 1) -> PyToken {
        let idx = pos + offset
        return idx < tokens.count ? tokens[idx] : PyToken(kind: .eof, line: tokens.last?.line ?? 1)
    }

    private var isAtEnd: Bool { current.kind == .eof }

    @discardableResult
    private mutating func advance() -> PyToken {
        let tok = current
        if pos < tokens.count { pos += 1 }
        return tok
    }

    private func checkOp(_ s: String) -> Bool {
        if case .op(let op) = current.kind { return op == s }
        return false
    }

    private func checkKeyword(_ s: String) -> Bool {
        if case .keyword(let kw) = current.kind { return kw == s }
        return false
    }

    private mutating func matchOp(_ s: String) -> Bool {
        if checkOp(s) { advance(); return true }
        return false
    }

    private mutating func matchKeyword(_ s: String) -> Bool {
        if checkKeyword(s) { advance(); return true }
        return false
    }

    private mutating func expectOp(_ s: String) throws {
        guard matchOp(s) else {
            throw PySyntaxError(message: "expected '\(s)'", line: current.line)
        }
    }

    private mutating func expectKeyword(_ s: String) throws {
        guard matchKeyword(s) else {
            throw PySyntaxError(message: "expected '\(s)'", line: current.line)
        }
    }

    private mutating func expectIdent() throws -> String {
        if case .ident(let name) = current.kind {
            advance()
            return name
        }
        throw PySyntaxError(message: "expected identifier", line: current.line)
    }

    private mutating func skipNewlines() {
        while current.kind == .newline { advance() }
    }

    // MARK: - Module & Statements

    mutating func parseModule() throws -> [PyStmt] {
        var stmts: [PyStmt] = []
        skipNewlines()
        while !isAtEnd {
            stmts.append(contentsOf: try parseStatement())
            skipNewlines()
        }
        return stmts
    }

    private mutating func parseStatement() throws -> [PyStmt] {
        if checkOp("@") {
            return [try parseDecorated()]
        }
        if case .keyword(let kw) = current.kind {
            switch kw {
            case "if": return [try parseIf()]
            case "while": return [try parseWhile()]
            case "for": return [try parseFor()]
            case "def": return [try parseFuncDef(decorators: [])]
            case "class": return [try parseClassDef(decorators: [])]
            case "try": return [try parseTry()]
            case "with": return [try parseWith()]
            default: break
            }
        }
        return try parseSimpleStmtLine()
    }

    private mutating func parseDecorated() throws -> PyStmt {
        var decorators: [PyExpr] = []
        while matchOp("@") {
            let expr = try parseNamedExpr()
            if current.kind == .newline { advance() }
            decorators.append(expr)
        }
        if checkKeyword("def") {
            return try parseFuncDef(decorators: decorators)
        }
        if checkKeyword("class") {
            return try parseClassDef(decorators: decorators)
        }
        throw PySyntaxError(message: "decorator must precede def or class", line: current.line)
    }

    private mutating func parseSimpleStmtLine() throws -> [PyStmt] {
        var stmts: [PyStmt] = []
        stmts.append(try parseSmallStmt())
        while matchOp(";") {
            if current.kind == .newline || current.kind == .eof || current.kind == .dedent { break }
            stmts.append(try parseSmallStmt())
        }
        if current.kind == .newline { advance() }
        return stmts
    }

    private mutating func parseSmallStmt() throws -> PyStmt {
        let line = current.line
        if matchKeyword("pass") { return .pass(line: line) }
        if matchKeyword("break") { return .break(line: line) }
        if matchKeyword("continue") { return .continue(line: line) }
        if matchKeyword("return") {
            if current.kind == .newline || checkOp(";") || current.kind == .eof || current.kind == .dedent {
                return .return(nil, line: line)
            }
            return .return(try parseTestList(), line: line)
        }
        if matchKeyword("raise") {
            if current.kind == .newline || checkOp(";") || current.kind == .eof || current.kind == .dedent {
                return .raise(expr: nil, cause: nil, line: line)
            }
            let exc = try parseTest()
            var cause: PyExpr?
            if matchKeyword("from") { cause = try parseTest() }
            return .raise(expr: exc, cause: cause, line: line)
        }
        if matchKeyword("assert") {
            let test = try parseTest()
            var msg: PyExpr?
            if matchOp(",") { msg = try parseTest() }
            return .assert(test: test, message: msg, line: line)
        }
        if matchKeyword("del") {
            let targets = try parseTargetList()
            return .del(targets: targets, line: line)
        }
        if matchKeyword("import") {
            return try parseImport(line: line)
        }
        if matchKeyword("from") {
            return try parseFromImport(line: line)
        }
        if matchKeyword("global") {
            var names = [try expectIdent()]
            while matchOp(",") { names.append(try expectIdent()) }
            return .global(names, line: line)
        }
        if matchKeyword("nonlocal") {
            var names = [try expectIdent()]
            while matchOp(",") { names.append(try expectIdent()) }
            return .nonlocal(names, line: line)
        }

        // Yield expression statement
        if checkKeyword("yield") {
            return .expr(try parseYieldExpr(), line: line)
        }

        // Expression, assignment, annotated assignment, or augmented assignment
        let first = try parseStarExprList()

        // Annotated assignment: `x: int = 5` or `x: int`
        if matchOp(":") {
            _ = try parseTest() // Parse and ignore type annotation
            if matchOp("=") {
                let value = checkKeyword("yield") ? try parseYieldExpr() : try parseTestList()
                let target = try exprToTarget(first, line: line)
                return .assign(targets: [target], value: value, line: line)
            }
            return .pass(line: line)
        }

        // Augmented assignment
        if case .op(let op) = current.kind, Self.augAssignOps.contains(op) {
            advance()
            let value = checkKeyword("yield") ? try parseYieldExpr() : try parseTestList()
            let target = try exprToTarget(first, line: line)
            return .augAssign(target: target, op: String(op.dropLast()), value: value, line: line)
        }

        // Chained assignment: `a = b = expr`
        if checkOp("=") {
            var targets: [PyTarget] = [try exprToTarget(first, line: line)]
            var rhs: PyExpr = first
            while matchOp("=") {
                let next = checkKeyword("yield") ? try parseYieldExpr() : try parseStarExprList()
                if checkOp("=") {
                    targets.append(try exprToTarget(next, line: line))
                } else {
                    rhs = next
                }
            }
            return .assign(targets: targets, value: rhs, line: line)
        }

        return .expr(first, line: line)
    }

    private static let augAssignOps: Set<String> = [
        "+=", "-=", "*=", "/=", "//=", "%=", "**=", "@=", "&=", "|=", "^=", "<<=", ">>="
    ]

    private mutating func parseSuite() throws -> [PyStmt] {
        if current.kind == .newline {
            skipNewlines()
            guard current.kind == .indent else {
                throw PySyntaxError(message: "expected an indented block", line: current.line)
            }
            advance()
            var body: [PyStmt] = []
            skipNewlines()
            while !isAtEnd && current.kind != .dedent {
                body.append(contentsOf: try parseStatement())
                skipNewlines()
            }
            guard current.kind == .dedent else {
                throw PySyntaxError(message: "expected dedent", line: current.line)
            }
            advance()
            return body
        } else {
            return try parseSimpleStmtLine()
        }
    }

    private mutating func parseIf() throws -> PyStmt {
        let line = current.line
        try expectKeyword("if")
        var branches: [(PyExpr, [PyStmt])] = []
        let cond = try parseNamedExpr()
        try expectOp(":")
        branches.append((cond, try parseSuite()))
        while matchKeyword("elif") {
            let elifCond = try parseNamedExpr()
            try expectOp(":")
            branches.append((elifCond, try parseSuite()))
        }
        var elseBody: [PyStmt] = []
        if matchKeyword("else") {
            try expectOp(":")
            elseBody = try parseSuite()
        }
        return .if(branches: branches, elseBody: elseBody, line: line)
    }

    private mutating func parseWhile() throws -> PyStmt {
        let line = current.line
        try expectKeyword("while")
        let cond = try parseNamedExpr()
        try expectOp(":")
        let body = try parseSuite()
        var elseBody: [PyStmt] = []
        if matchKeyword("else") {
            try expectOp(":")
            elseBody = try parseSuite()
        }
        return .while(condition: cond, body: body, elseBody: elseBody, line: line)
    }

    private mutating func parseFor() throws -> PyStmt {
        let line = current.line
        try expectKeyword("for")
        let target = try parseForTarget()
        try expectKeyword("in")
        let iterable = try parseTestList()
        try expectOp(":")
        let body = try parseSuite()
        var elseBody: [PyStmt] = []
        if matchKeyword("else") {
            try expectOp(":")
            elseBody = try parseSuite()
        }
        return .for(target: target, iterable: iterable, body: body, elseBody: elseBody, line: line)
    }

    private mutating func parseFuncDef(decorators: [PyExpr]) throws -> PyStmt {
        let line = current.line
        try expectKeyword("def")
        let name = try expectIdent()
        try expectOp("(")
        let params = try parseParameters(closing: ")")
        try expectOp(")")
        if matchOp("->") {
            _ = try parseTest() // ignore return type annotation
        }
        try expectOp(":")
        let body = try parseSuite()
        return .funcDef(name: name, params: params, body: body, decorators: decorators, line: line)
    }

    private mutating func parseParameters(closing: String) throws -> [PyParam] {
        var params: [PyParam] = []
        var seenVarArgs = false
        while !checkOp(closing) && !isAtEnd {
            if matchOp("/") {
                _ = matchOp(",")
                continue
            }
            if matchOp("**") {
                let name = try expectIdent()
                if closing == ")" && matchOp(":") { _ = try parseTest() }
                params.append(PyParam(name: name, kind: .kwArgs, defaultValue: nil))
                _ = matchOp(",")
                continue
            }
            if matchOp("*") {
                seenVarArgs = true
                if case .ident(let name) = current.kind {
                    advance()
                    if closing == ")" && matchOp(":") { _ = try parseTest() }
                    params.append(PyParam(name: name, kind: .varArgs, defaultValue: nil))
                }
                _ = matchOp(",")
                continue
            }
            let name = try expectIdent()
            if closing == ")" && matchOp(":") {
                _ = try parseTest()
            }
            var defaultExpr: PyExpr?
            if matchOp("=") {
                defaultExpr = try parseTest()
            }
            params.append(PyParam(name: name, kind: seenVarArgs ? .kwOnly : .normal, defaultValue: defaultExpr))
            if !matchOp(",") { break }
        }
        return params
    }

    private mutating func parseClassDef(decorators: [PyExpr]) throws -> PyStmt {
        let line = current.line
        try expectKeyword("class")
        let name = try expectIdent()
        var bases: [PyExpr] = []
        if matchOp("(") {
            while !checkOp(")") && !isAtEnd {
                // Ignore metaclass=... keywords gracefully
                if case .ident = current.kind, case .op("=") = peek().kind {
                    advance(); advance()
                    _ = try parseTest()
                } else {
                    bases.append(try parseTest())
                }
                if !matchOp(",") { break }
            }
            try expectOp(")")
        }
        try expectOp(":")
        let body = try parseSuite()
        return .classDef(name: name, bases: bases, body: body, decorators: decorators, line: line)
    }

    private mutating func parseTry() throws -> PyStmt {
        let line = current.line
        try expectKeyword("try")
        try expectOp(":")
        let body = try parseSuite()
        var handlers: [PyExceptHandler] = []
        while matchKeyword("except") {
            let hLine = current.line
            var excType: PyExpr?
            var excName: String?
            if !checkOp(":") {
                excType = try parseTest()
                if matchKeyword("as") {
                    excName = try expectIdent()
                }
            }
            try expectOp(":")
            let hBody = try parseSuite()
            handlers.append(PyExceptHandler(type: excType, name: excName, body: hBody, line: hLine))
        }
        var elseBody: [PyStmt] = []
        if matchKeyword("else") {
            try expectOp(":")
            elseBody = try parseSuite()
        }
        var finallyBody: [PyStmt] = []
        if matchKeyword("finally") {
            try expectOp(":")
            finallyBody = try parseSuite()
        }
        return .try(body: body, handlers: handlers, elseBody: elseBody, finallyBody: finallyBody, line: line)
    }

    private mutating func parseWith() throws -> PyStmt {
        let line = current.line
        try expectKeyword("with")
        var items: [(PyExpr, PyTarget?)] = []
        repeat {
            let expr = try parseTest()
            var target: PyTarget?
            if matchKeyword("as") {
                target = try parseSingleTarget()
            }
            items.append((expr, target))
        } while matchOp(",")
        try expectOp(":")
        let body = try parseSuite()
        return .with(items: items, body: body, line: line)
    }

    private mutating func parseImport(line: Int) throws -> PyStmt {
        var aliases: [(String, String?)] = []
        repeat {
            var name = try expectIdent()
            while matchOp(".") { name += "." + (try expectIdent()) }
            var alias: String?
            if matchKeyword("as") { alias = try expectIdent() }
            aliases.append((name, alias))
        } while matchOp(",")
        return .import(aliases: aliases, line: line)
    }

    private mutating func parseFromImport(line: Int) throws -> PyStmt {
        var module = ""
        while matchOp(".") { module += "." }
        if case .ident = current.kind {
            module += try expectIdent()
            while matchOp(".") { module += "." + (try expectIdent()) }
        }
        try expectKeyword("import")
        if matchOp("*") {
            return .fromImport(module: module, names: [("*", nil)], line: line)
        }
        let parenthesized = matchOp("(")
        var names: [(String, String?)] = []
        while !isAtEnd {
            if parenthesized && checkOp(")") { break }
            let name = try expectIdent()
            var alias: String?
            if matchKeyword("as") { alias = try expectIdent() }
            names.append((name, alias))
            if !matchOp(",") { break }
        }
        if parenthesized { try expectOp(")") }
        return .fromImport(module: module, names: names, line: line)
    }

    // MARK: - Targets

    private mutating func parseTargetList() throws -> [PyTarget] {
        var targets: [PyTarget] = [try parseSingleTarget()]
        while matchOp(",") {
            if current.kind == .newline || checkOp(";") || checkKeyword("in") || checkOp(":") { break }
            targets.append(try parseSingleTarget())
        }
        return targets
    }

    private mutating func parseForTarget() throws -> PyTarget {
        var items: [PyTarget] = [try parseForSingleTarget()]
        var isTuple = false
        while matchOp(",") {
            isTuple = true
            if checkKeyword("in") { break }
            items.append(try parseForSingleTarget())
        }
        return isTuple ? .tuple(items) : items[0]
    }

    private mutating func parseForSingleTarget() throws -> PyTarget {
        if matchOp("*") {
            return .starred(try parseForSingleTarget())
        }
        let expr = try parseBitOr()
        return try exprToTarget(expr, line: current.line)
    }

    private mutating func parseSingleTarget() throws -> PyTarget {
        let expr = try parsePrimary()
        return try exprToTarget(expr, line: current.line)
    }

    private func exprToTarget(_ expr: PyExpr, line: Int) throws -> PyTarget {
        switch expr {
        case .name(let name, _):
            return .name(name)
        case .attribute(let obj, let name, _):
            return .attribute(obj, name)
        case .subscript(let obj, let key, _):
            return .subscript(obj, key)
        case .tuple(let items), .list(let items):
            var targets: [PyTarget] = []
            for item in items {
                switch item {
                case .value(let e):
                    targets.append(try exprToTarget(e, line: line))
                case .starred(let e):
                    targets.append(.starred(try exprToTarget(e, line: line)))
                }
            }
            return .tuple(targets)
        default:
            throw PySyntaxError(message: "cannot assign to expression", line: line)
        }
    }

    // MARK: - Expressions

    private mutating func parseYieldExpr() throws -> PyExpr {
        let line = current.line
        try expectKeyword("yield")
        if matchKeyword("from") {
            return .yieldFrom(try parseTest(), line: line)
        }
        if current.kind == .newline || checkOp(";") || checkOp(")") || checkOp("]") || checkOp("}") || current.kind == .eof {
            return .yield(nil, line: line)
        }
        return .yield(try parseTestList(), line: line)
    }

    private mutating func parseStarExprList() throws -> PyExpr {
        var items: [PyCollectionItem] = []
        var isTuple = false
        items.append(try parseStarOrNamedExpr())
        while matchOp(",") {
            isTuple = true
            if current.kind == .newline || checkOp(";") || checkOp("=") || checkOp(":") || current.kind == .eof || current.kind == .dedent {
                break
            }
            items.append(try parseStarOrNamedExpr())
        }
        if isTuple {
            return .tuple(items)
        }
        switch items[0] {
        case .value(let e): return e
        case .starred: return .tuple(items)
        }
    }

    private mutating func parseStarOrNamedExpr() throws -> PyCollectionItem {
        if matchOp("*") {
            return .starred(try parseBitOr())
        }
        return .value(try parseNamedExpr())
    }

    private mutating func parseTestList() throws -> PyExpr {
        var items: [PyCollectionItem] = [try parseStarOrNamedExpr()]
        var isTuple = false
        while matchOp(",") {
            isTuple = true
            if current.kind == .newline || checkOp(";") || checkOp(":") || checkOp(")") || checkOp("]") || checkOp("}") || current.kind == .eof {
                break
            }
            items.append(try parseStarOrNamedExpr())
        }
        if isTuple { return .tuple(items) }
        switch items[0] {
        case .value(let e): return e
        case .starred: return .tuple(items)
        }
    }

    private mutating func parseNamedExpr() throws -> PyExpr {
        let expr = try parseTest()
        if matchOp(":=") {
            guard case .name(let name, let line) = expr else {
                throw PySyntaxError(message: "cannot use assignment expression with non-name", line: current.line)
            }
            let val = try parseTest()
            return .walrus(name: name, value: val, line: line)
        }
        return expr
    }

    private mutating func parseTest() throws -> PyExpr {
        if checkKeyword("lambda") {
            return try parseLambda()
        }
        let expr = try parseOr()
        if matchKeyword("if") {
            let cond = try parseOr()
            try expectKeyword("else")
            let elseExpr = try parseTest()
            return .ternary(body: expr, condition: cond, elseBody: elseExpr)
        }
        return expr
    }

    private mutating func parseLambda() throws -> PyExpr {
        let line = current.line
        try expectKeyword("lambda")
        let params = try parseParameters(closing: ":")
        try expectOp(":")
        let body = try parseTest()
        return .lambda(params: params, body: body, line: line)
    }

    private mutating func parseOr() throws -> PyExpr {
        let line = current.line
        var values = [try parseAnd()]
        while matchKeyword("or") {
            values.append(try parseAnd())
        }
        return values.count == 1 ? values[0] : .boolOp(op: "or", values: values, line: line)
    }

    private mutating func parseAnd() throws -> PyExpr {
        let line = current.line
        var values = [try parseNot()]
        while matchKeyword("and") {
            values.append(try parseNot())
        }
        return values.count == 1 ? values[0] : .boolOp(op: "and", values: values, line: line)
    }

    private mutating func parseNot() throws -> PyExpr {
        let line = current.line
        if matchKeyword("not") {
            return .unary(op: "not", operand: try parseNot(), line: line)
        }
        return try parseComparison()
    }

    private mutating func parseComparison() throws -> PyExpr {
        let line = current.line
        let left = try parseBitOr()
        var ops: [(String, PyExpr)] = []
        while let op = parseComparisonOp() {
            ops.append((op, try parseBitOr()))
        }
        return ops.isEmpty ? left : .compare(left: left, ops: ops, line: line)
    }

    private mutating func parseComparisonOp() -> String? {
        if case .op(let op) = current.kind, ["<", ">", "<=", ">=", "==", "!="].contains(op) {
            advance()
            return op
        }
        if matchKeyword("in") { return "in" }
        if checkKeyword("not") && peek().kind == .keyword("in") {
            advance(); advance()
            return "not in"
        }
        if matchKeyword("is") {
            if matchKeyword("not") { return "is not" }
            return "is"
        }
        return nil
    }

    private mutating func parseBitOr() throws -> PyExpr {
        var left = try parseBitXor()
        while matchOp("|") {
            left = .binary(op: "|", left: left, right: try parseBitXor(), line: current.line)
        }
        return left
    }

    private mutating func parseBitXor() throws -> PyExpr {
        var left = try parseBitAnd()
        while matchOp("^") {
            left = .binary(op: "^", left: left, right: try parseBitAnd(), line: current.line)
        }
        return left
    }

    private mutating func parseBitAnd() throws -> PyExpr {
        var left = try parseShift()
        while matchOp("&") {
            left = .binary(op: "&", left: left, right: try parseShift(), line: current.line)
        }
        return left
    }

    private mutating func parseShift() throws -> PyExpr {
        var left = try parseAddSub()
        while checkOp("<<") || checkOp(">>") {
            let line = current.line
            guard case .op(let op) = advance().kind else { break }
            left = .binary(op: op, left: left, right: try parseAddSub(), line: line)
        }
        return left
    }

    private mutating func parseAddSub() throws -> PyExpr {
        var left = try parseMulDiv()
        while checkOp("+") || checkOp("-") {
            let line = current.line
            guard case .op(let op) = advance().kind else { break }
            left = .binary(op: op, left: left, right: try parseMulDiv(), line: line)
        }
        return left
    }

    private mutating func parseMulDiv() throws -> PyExpr {
        var left = try parseUnary()
        while checkOp("*") || checkOp("/") || checkOp("//") || checkOp("%") || checkOp("@") {
            let line = current.line
            guard case .op(let op) = advance().kind else { break }
            left = .binary(op: op, left: left, right: try parseUnary(), line: line)
        }
        return left
    }

    private mutating func parseUnary() throws -> PyExpr {
        let line = current.line
        if checkOp("+") || checkOp("-") || checkOp("~") {
            guard case .op(let op) = advance().kind else { return try parsePower() }
            return .unary(op: op, operand: try parseUnary(), line: line)
        }
        return try parsePower()
    }

    private mutating func parsePower() throws -> PyExpr {
        let base = try parsePrimary()
        if matchOp("**") {
            let line = current.line
            let exp = try parseUnary() // Right-associative: 2 ** -3 == 2 ** (-3)
            return .binary(op: "**", left: base, right: exp, line: line)
        }
        return base
    }

    private mutating func parsePrimary() throws -> PyExpr {
        var expr = try parseAtom()
        while true {
            let line = current.line
            if matchOp(".") {
                let attr = try expectIdent()
                expr = .attribute(object: expr, name: attr, line: line)
            } else if matchOp("(") {
                let args = try parseCallArguments()
                try expectOp(")")
                expr = .call(callee: expr, args: args, line: line)
            } else if matchOp("[") {
                let key = try parseSubscriptKey()
                try expectOp("]")
                expr = .subscript(object: expr, key: key, line: line)
            } else {
                break
            }
        }
        return expr
    }

    private mutating func parseCallArguments() throws -> [PyCallArg] {
        var args: [PyCallArg] = []
        while !checkOp(")") && !isAtEnd {
            if matchOp("**") {
                args.append(.doubleStarKwargs(try parseTest()))
            } else if matchOp("*") {
                args.append(.starArgs(try parseTest()))
            } else if case .ident(let kw) = current.kind, case .op("=") = peek().kind {
                advance(); advance()
                args.append(.keyword(kw, try parseTest()))
            } else {
                let expr = try parseNamedExpr()
                if checkKeyword("for") {
                    let clauses = try parseCompClauses()
                    args.append(.positional(.genExpr(element: expr, clauses: clauses)))
                } else {
                    args.append(.positional(expr))
                }
            }
            if !matchOp(",") { break }
        }
        return args
    }

    private mutating func parseSubscriptKey() throws -> PySubscriptKey {
        // Check if this is a slice or index (or tuple of indices).
        var first: PyExpr?
        if !checkOp(":") {
            first = try parseTest()
        }
        if matchOp(":") {
            var stop: PyExpr?
            var step: PyExpr?
            if !checkOp(":") && !checkOp("]") {
                stop = try parseTest()
            }
            if matchOp(":") {
                if !checkOp("]") {
                    step = try parseTest()
                }
            }
            return .slice(start: first, stop: stop, step: step)
        }
        // Multi-index tuple: `a[1, 2]`
        if matchOp(",") {
            var items: [PyCollectionItem] = [.value(first!)]
            while !checkOp("]") && !isAtEnd {
                items.append(.value(try parseTest()))
                if !matchOp(",") { break }
            }
            return .index(.tuple(items))
        }
        return .index(first!)
    }

    private mutating func parseAtom() throws -> PyExpr {
        let tok = current
        switch tok.kind {
        case .keyword("None"):
            advance(); return .none
        case .keyword("True"):
            advance(); return .bool(true)
        case .keyword("False"):
            advance(); return .bool(false)
        case .int(let n):
            advance(); return .int(n)
        case .float(let f):
            advance(); return .float(f)
        case .imag(let im):
            advance(); return .imag(im)
        case .op("..."):
            advance(); return .ellipsis
        case .string, .fstring:
            return try parseStringConcatenation()
        case .bytes(var b):
            advance()
            while case .bytes(let more) = current.kind {
                b.append(contentsOf: more)
                advance()
            }
            return .bytes(b)
        case .ident(let name):
            advance(); return .name(name, line: tok.line)
        case .op("("):
            return try parseParenExpr()
        case .op("["):
            return try parseListExpr()
        case .op("{"):
            return try parseDictOrSetExpr()
        default:
            throw PySyntaxError(message: "unexpected token '\(tok.kind)'", line: tok.line)
        }
    }

    private mutating func parseStringConcatenation() throws -> PyExpr {
        var segments: [PyFStringSegment] = []
        var hasFString = false
        var plain = ""
        while true {
            switch current.kind {
            case .string(let s):
                advance()
                if hasFString { segments.append(.literal(s)) } else { plain += s }
            case .fstring(let raw):
                let fLine = current.line
                advance()
                if !hasFString {
                    hasFString = true
                    if !plain.isEmpty { segments.append(.literal(plain)) }
                }
                segments.append(contentsOf: try parseFString(raw, line: fLine))
            default:
                return hasFString ? .fstring(segments) : .string(plain)
            }
        }
    }

    private func parseFString(_ raw: String, line: Int) throws -> [PyFStringSegment] {
        let chars = Array(raw)
        var idx = 0
        var segments: [PyFStringSegment] = []
        var literal = ""

        while idx < chars.count {
            let c = chars[idx]
            if c == "{" {
                if idx + 1 < chars.count && chars[idx + 1] == "{" {
                    literal.append("{")
                    idx += 2
                    continue
                }
                if !literal.isEmpty {
                    segments.append(.literal(literal))
                    literal = ""
                }
                idx += 1
                // Scan balanced expression inside `{...}` respecting nested quotes & brackets.
                var depth = 0
                var inQuote: Character? = nil
                var exprChars: [Character] = []
                var formatSpec: String? = nil
                var conversion: Character? = nil
                var debugPrefix: String? = nil

                while idx < chars.count {
                    let ch = chars[idx]
                    if let q = inQuote {
                        exprChars.append(ch)
                        if ch == "\\" && idx + 1 < chars.count {
                            idx += 1
                            exprChars.append(chars[idx])
                        } else if ch == q {
                            inQuote = nil
                        }
                        idx += 1
                        continue
                    }
                    if ch == "'" || ch == "\"" {
                        inQuote = ch
                        exprChars.append(ch)
                        idx += 1
                        continue
                    }
                    if ch == "(" || ch == "[" || ch == "{" {
                        depth += 1
                        exprChars.append(ch)
                        idx += 1
                        continue
                    }
                    if ch == ")" || ch == "]" {
                        depth -= 1
                        exprChars.append(ch)
                        idx += 1
                        continue
                    }
                    if ch == "}" {
                        if depth == 0 {
                            idx += 1
                            break
                        }
                        depth -= 1
                        exprChars.append(ch)
                        idx += 1
                        continue
                    }
                    if depth == 0 && ch == ":" {
                        // Read format spec until matching '}'
                        idx += 1
                        var specChars: [Character] = []
                        var specDepth = 0
                        while idx < chars.count {
                            let sc = chars[idx]
                            if sc == "{" { specDepth += 1 }
                            else if sc == "}" {
                                if specDepth == 0 { idx += 1; break }
                                specDepth -= 1
                            }
                            specChars.append(sc)
                            idx += 1
                        }
                        formatSpec = String(specChars)
                        break
                    }
                    if depth == 0 && ch == "!" && idx + 1 < chars.count && ["r", "s", "a"].contains(chars[idx + 1]) {
                        let nextIsEnd = idx + 2 >= chars.count || chars[idx + 2] == "}" || chars[idx + 2] == ":"
                        if nextIsEnd {
                            conversion = chars[idx + 1]
                            idx += 2
                            continue
                        }
                    }
                    exprChars.append(ch)
                    idx += 1
                }

                var exprText = String(exprChars)
                // Support f"{x=}" debug specifier.
                let trimmedRight = exprText.replacingOccurrences(of: #"\s+$"#, with: "", options: .regularExpression)
                if trimmedRight.hasSuffix("=") && !trimmedRight.hasSuffix("==") && !trimmedRight.hasSuffix("!=") && !trimmedRight.hasSuffix("<=") && !trimmedRight.hasSuffix(">=") && !trimmedRight.hasSuffix(":=") {
                    debugPrefix = exprText
                    exprText = String(trimmedRight.dropLast())
                    if conversion == nil && formatSpec == nil { conversion = "r" }
                }

                let parsed = try PythonParser.parseExpression(exprText)
                segments.append(.expression(expr: parsed, debugPrefix: debugPrefix, conversion: conversion, formatSpec: formatSpec))
            } else if c == "}" {
                if idx + 1 < chars.count && chars[idx + 1] == "}" {
                    literal.append("}")
                    idx += 2
                    continue
                }
                throw PySyntaxError(message: "f-string: single '}' is not allowed", line: line)
            } else {
                literal.append(c)
                idx += 1
            }
        }
        if !literal.isEmpty {
            segments.append(.literal(literal))
        }
        return segments
    }

    private mutating func parseParenExpr() throws -> PyExpr {
        try expectOp("(")
        if matchOp(")") { return .tuple([]) }
        if checkKeyword("yield") {
            let y = try parseYieldExpr()
            try expectOp(")")
            return y
        }
        let first = try parseStarOrNamedExpr()
        if case .value(let expr) = first, checkKeyword("for") {
            let clauses = try parseCompClauses()
            try expectOp(")")
            return .genExpr(element: expr, clauses: clauses)
        }
        if matchOp(",") {
            var items: [PyCollectionItem] = [first]
            while !checkOp(")") && !isAtEnd {
                items.append(try parseStarOrNamedExpr())
                if !matchOp(",") { break }
            }
            try expectOp(")")
            return .tuple(items)
        }
        try expectOp(")")
        switch first {
        case .value(let expr): return expr
        case .starred: return .tuple([first])
        }
    }

    private mutating func parseListExpr() throws -> PyExpr {
        try expectOp("[")
        if matchOp("]") { return .list([]) }
        let first = try parseStarOrNamedExpr()
        if case .value(let expr) = first, checkKeyword("for") {
            let clauses = try parseCompClauses()
            try expectOp("]")
            return .listComp(element: expr, clauses: clauses)
        }
        var items: [PyCollectionItem] = [first]
        while matchOp(",") {
            if checkOp("]") { break }
            items.append(try parseStarOrNamedExpr())
        }
        try expectOp("]")
        return .list(items)
    }

    private mutating func parseDictOrSetExpr() throws -> PyExpr {
        try expectOp("{")
        if matchOp("}") { return .dict([]) }

        // Dict unpacking first: `{**a, ...}`
        if matchOp("**") {
            var items: [PyDictItem] = [.unpack(try parseBitOr())]
            while matchOp(",") {
                if checkOp("}") { break }
                if matchOp("**") {
                    items.append(.unpack(try parseBitOr()))
                } else {
                    let k = try parseTest()
                    try expectOp(":")
                    let v = try parseTest()
                    items.append(.pair(k, v))
                }
            }
            try expectOp("}")
            return .dict(items)
        }

        let first = try parseStarOrNamedExpr()
        // Dict literal or dict comprehension
        if case .value(let key) = first, matchOp(":") {
            let value = try parseTest()
            if checkKeyword("for") {
                let clauses = try parseCompClauses()
                try expectOp("}")
                return .dictComp(key: key, value: value, clauses: clauses)
            }
            var items: [PyDictItem] = [.pair(key, value)]
            while matchOp(",") {
                if checkOp("}") { break }
                if matchOp("**") {
                    items.append(.unpack(try parseBitOr()))
                } else {
                    let k = try parseTest()
                    try expectOp(":")
                    let v = try parseTest()
                    items.append(.pair(k, v))
                }
            }
            try expectOp("}")
            return .dict(items)
        }

        // Set comprehension
        if case .value(let elem) = first, checkKeyword("for") {
            let clauses = try parseCompClauses()
            try expectOp("}")
            return .setComp(element: elem, clauses: clauses)
        }

        // Set literal
        var items: [PyCollectionItem] = [first]
        while matchOp(",") {
            if checkOp("}") { break }
            items.append(try parseStarOrNamedExpr())
        }
        try expectOp("}")
        return .set(items)
    }

    private mutating func parseCompClauses() throws -> [PyCompClause] {
        var clauses: [PyCompClause] = []
        while matchKeyword("for") {
            let target = try parseForTarget()
            try expectKeyword("in")
            let iterable = try parseOr()
            var conditions: [PyExpr] = []
            while matchKeyword("if") {
                conditions.append(try parseOr())
            }
            clauses.append(PyCompClause(target: target, iterable: iterable, conditions: conditions))
        }
        return clauses
    }
}
