import Foundation

indirect enum PyStmt: Sendable {
    case expr(PyExpr, line: Int)
    case assign(targets: [PyTarget], value: PyExpr, line: Int)
    case augAssign(target: PyTarget, op: String, value: PyExpr, line: Int)
    case del(targets: [PyTarget], line: Int)
    case `if`(branches: [(PyExpr, [PyStmt])], elseBody: [PyStmt], line: Int)
    case `while`(condition: PyExpr, body: [PyStmt], elseBody: [PyStmt], line: Int)
    case `for`(target: PyTarget, iterable: PyExpr, body: [PyStmt], elseBody: [PyStmt], line: Int)
    case `break`(line: Int)
    case `continue`(line: Int)
    case pass(line: Int)
    case `return`(PyExpr?, line: Int)
    case raise(expr: PyExpr?, cause: PyExpr?, line: Int)
    case assert(test: PyExpr, message: PyExpr?, line: Int)
    case funcDef(name: String, params: [PyParam], body: [PyStmt], decorators: [PyExpr], line: Int)
    case classDef(name: String, bases: [PyExpr], body: [PyStmt], decorators: [PyExpr], line: Int)
    case `try`(body: [PyStmt], handlers: [PyExceptHandler], elseBody: [PyStmt], finallyBody: [PyStmt], line: Int)
    case with(items: [(PyExpr, PyTarget?)], body: [PyStmt], line: Int)
    case `import`(aliases: [(module: String, alias: String?)], line: Int)
    case fromImport(module: String, names: [(name: String, alias: String?)], line: Int)
    case global([String], line: Int)
    case nonlocal([String], line: Int)
}

struct PyExceptHandler: Sendable {
    let type: PyExpr?
    let name: String?
    let body: [PyStmt]
    let line: Int
}

struct PyParam: Sendable {
    enum Kind: Sendable {
        case normal
        case varArgs
        case kwOnly
        case kwArgs
    }
    let name: String
    let kind: Kind
    let defaultValue: PyExpr?
}

indirect enum PyTarget: Sendable {
    case name(String)
    case attribute(PyExpr, String)
    case `subscript`(PyExpr, PySubscriptKey)
    case tuple([PyTarget])
    case starred(PyTarget)
}

enum PySubscriptKey: Sendable {
    case index(PyExpr)
    case slice(start: PyExpr?, stop: PyExpr?, step: PyExpr?)
}

enum PyCallArg: Sendable {
    case positional(PyExpr)
    case keyword(String, PyExpr)
    case starArgs(PyExpr)
    case doubleStarKwargs(PyExpr)
}

enum PyCollectionItem: Sendable {
    case value(PyExpr)
    case starred(PyExpr)
}

enum PyDictItem: Sendable {
    case pair(PyExpr, PyExpr)
    case unpack(PyExpr)
}

struct PyCompClause: Sendable {
    let target: PyTarget
    let iterable: PyExpr
    let conditions: [PyExpr]
}

enum PyFStringSegment: Sendable {
    case literal(String)
    case expression(expr: PyExpr, debugPrefix: String?, conversion: Character?, formatSpec: String?)
}

indirect enum PyExpr: Sendable {
    case none
    case bool(Bool)
    case int(PyBigInt)
    case float(Double)
    case imag(Double)
    case string(String)
    case bytes([UInt8])
    case fstring([PyFStringSegment])
    case ellipsis
    case name(String, line: Int)
    case tuple([PyCollectionItem])
    case list([PyCollectionItem])
    case set([PyCollectionItem])
    case dict([PyDictItem])
    case listComp(element: PyExpr, clauses: [PyCompClause])
    case setComp(element: PyExpr, clauses: [PyCompClause])
    case genExpr(element: PyExpr, clauses: [PyCompClause])
    case dictComp(key: PyExpr, value: PyExpr, clauses: [PyCompClause])
    case unary(op: String, operand: PyExpr, line: Int)
    case binary(op: String, left: PyExpr, right: PyExpr, line: Int)
    case boolOp(op: String, values: [PyExpr], line: Int)
    case compare(left: PyExpr, ops: [(String, PyExpr)], line: Int)
    case ternary(body: PyExpr, condition: PyExpr, elseBody: PyExpr)
    case walrus(name: String, value: PyExpr, line: Int)
    case lambda(params: [PyParam], body: PyExpr, line: Int)
    case call(callee: PyExpr, args: [PyCallArg], line: Int)
    case attribute(object: PyExpr, name: String, line: Int)
    case `subscript`(object: PyExpr, key: PySubscriptKey, line: Int)
    case yield(PyExpr?, line: Int)
    case yieldFrom(PyExpr, line: Int)
}
