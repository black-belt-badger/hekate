"""Small executable subset of Quint's typechecked IR.

S is an immutable record. Sets, tuples and lists are immutable too. Generate
one Python function per operator so the inner exploration loop needn't walk
the IR for each of the millions of edges. Reject unrecognised constructs.
"""
from collections import namedtuple
from functools import reduce
import json
import re


def identifier(name):
    if not re.fullmatch("[a-zA-Z][a-zA-Z0-9_]*", name):
        raise ValueError(name)
    return name


INFIX = dict(and_="and", or_="or", eq="==", neq="!=", iff="==", iadd="+",
             isub="-", imul="*", ilt="<", igt=">", ilte="<=", igte=">=",
             union="|", exclude="-", subseteq="<=", concat="+", **{"in": "in"})
FORM = {
    "ite": "({1} if {0} else {2})", "implies": "(not {0} or {1})", "not": "(not {0})",
    "contains": "({1} in {0})", "size": "len({0})", "length": "len({0})",
    "append": "({0} + ({1},))", "indices": "frozenset(range(len({0})))",
    "nth": "at({0},{1})", "replaceAt": "replace({0},{1},{2})",
    "item": "{0}[{1}-1]", "to": "frozenset(range({0},{1}+1))",
    "range": "tuple(range({0},{1}))", "flatten": "frozenset().union(*{0})",
}


def expression(node, functions):
    kind = node["kind"]
    if kind in ("int", "bool", "str"):
        return repr(node["value"])
    if kind == "name":
        return "q_" + identifier(node["name"])
    if kind == "let":
        op = node["opdef"]
        assert op["qualifier"] in ("val", "pureval")
        body = expression(node["expr"], functions)
        return f'(lambda q_{identifier(op["name"])}: {body})({expression(op["expr"], functions)})'
    if kind != "app":
        raise ValueError(node)
    code, args = node["opcode"], node["args"]
    if code == "foldl":
        source, zero, fn = args
        a, b = [identifier(p["name"]) for p in fn["params"]]
        body = expression(fn["expr"], functions)
        return (f"reduce(lambda q_{a}, q_{b}: {body}, "
                f"{expression(source, functions)}, {expression(zero, functions)})")
    if code in ("map", "filter", "exists", "forall"):
        source, fn = args
        param, = fn["params"]
        name = "q_" + identifier(param["name"])
        loop = f"for {name} in {expression(source, functions)}"
        body = expression(fn["expr"], functions)
        if code == "filter":
            return f"frozenset({name} {loop} if {body})"
        call = {"map": "frozenset", "exists": "any", "forall": "all"}[code]
        return f"{call}({body} {loop})"
    if code == "field":
        return f'{expression(args[0], functions)}.{identifier(args[1]["value"])}'
    if code == "with":
        fields = {}
        while node.get("opcode") == "with":
            node, key, value = node["args"]
            name = identifier(key["value"])
            assert name not in fields
            fields[name] = expression(value, functions)
        updates = ", ".join(f"{k}={v}" for k, v in fields.items())
        return f"{expression(node, functions)}._replace({updates})"
    if code == "Rec":
        fields = [f'{identifier(k["value"])}={expression(v, functions)}'
                  for k, v in zip(args[::2], args[1::2], strict=True)]
        return f'State({", ".join(fields)})'
    values = [expression(a, functions) for a in args]
    if code in ("Set", "List", "Tup"):
        content = "(" + "".join(f"{v}," for v in values) + ")"
        return "frozenset(" + content + ")" if code == "Set" else content
    if code in ("and", "or"):
        code += "_"
    if code in INFIX:
        return "(" + f" {INFIX[code]} ".join(values) + ")"
    if code in FORM and FORM[code]:
        return FORM[code].format(*values)
    if code in functions:
        return f'q_{identifier(code)}({", ".join(values)})'
    raise ValueError(f"unsupported Quint operator {code}")


def at(seq, index):
    if index < 0:
        raise IndexError(index)
    return seq[index]


def replace(seq, index, value):
    at(seq, index)
    return seq[:index] + (value,) + seq[index+1:]


def shape(expr):
    """Discard source locations but keep operator, argument order and binding."""
    if expr["kind"] == "app":
        return (expr["opcode"], *map(shape, expr["args"]))
    if expr["kind"] == "name":
        return expr["name"]
    if expr["kind"] == "int":
        return expr["value"]
    raise ValueError(expr)


def weak_fairness(decls, reviewed):
    """Only WF_machine(advance) is supported. Never distribute it over choices."""
    fair = decls["Fair"]
    assert fair["qualifier"] == "temporal" and shape(fair["expr"]) == ("weakFair", "advance", "machine")
    action = decls["advance"]
    assert action["qualifier"] == "action"
    choice = action["expr"]["opdef"]
    assert choice["qualifier"] == "nondet" and choice["name"] == "edge"
    assert shape(choice["expr"]) == ("oneOf", ("ite", "Reviewed", ("AdvanceR", "machine"), ("Advance", "machine")))
    assert shape(action["expr"]["expr"]) == ("assign", "machine", ("item", "edge", 2))
    return "AdvanceR" if reviewed else "Advance"


def compile_model(path, constants, case_id):
    ir = json.loads(path.read_text())
    assert ir["stage"] == "typechecking" and not ir.get("errors")
    module, = ir["modules"]
    decls = module["declarations"]
    context = f"{case_id} ({module['name']})"
    declared = {d["name"]: d["typeAnnotation"]["kind"] for d in decls if d["kind"] == "const"}
    unknown = constants.keys() - declared.keys()
    missing = declared.keys() - constants.keys()
    problems = []
    if unknown:
        problems.append(f"unknown constants {', '.join(sorted(unknown))}")
    if missing:
        problems.append(f"missing constants {', '.join(sorted(missing))}")
    if problems:
        raise ValueError(f"{context}: {', '.join(problems)}")
    scalar_types = {"int": int, "bool": bool, "str": str}
    for name, kind in declared.items():
        if type(constants[name]) is not scalar_types.get(kind):
            raise ValueError(f"{context}: constant {name} requires {kind}")
    types = {d["name"]: d["type"] for d in decls if d["kind"] == "typedef"}
    fields = [field["fieldName"] for field in types["S"]["fields"]["fields"]]
    scope = dict(State=namedtuple("State", fields), at=at, replace=replace, reduce=reduce)
    functions = {d["name"] for d in decls if d["kind"] == "def"}
    lines = {}
    bindings = {}
    if module["name"] == "Interaction":
        scope["q_Fair"] = weak_fairness({d["name"]: d for d in decls}, constants["Reviewed"])
    for decl in decls:
        name = identifier(decl["name"])
        if name in ("Fair", "advance", "machine") and module["name"] == "Interaction":
            continue
        if decl.get("qualifier") == "temporal":
            expr = decl["expr"]
            if name == "Progress":
                operator, *members = shape(expr)
                assert operator == "and" and all(isinstance(m, str) for m in members)
                scope["q_Progress"] = members
            else:
                assert expr["opcode"] == "leadsTo"
                p, q = (expression(arg, functions) for arg in expr["args"])
                lines[name] = f"def q_{name}(q_machine): return ({p}, {q})"
        elif decl["kind"] == "const":
            scope["q_"+name] = constants[name]
            bindings[name] = f'const {name}: {decl["typeAnnotation"]["kind"]}'
        elif decl["kind"] == "def":
            node = decl["expr"]
            if node["kind"] == "lambda":
                params = ", ".join("q_" + identifier(p["name"]) for p in node["params"])
                lines[name] = f'def q_{name}({params}): return {expression(node["expr"], functions)}'
            else:
                lines[name] = f'q_{name} = {expression(node, functions)}'
        else:
            assert decl["kind"] == "typedef"
    exec(compile("\n".join(lines.values()), str(path), "exec"), scope)
    # Keep the actual compiler input on the functions consumed by Graph. Source
    # locations and Quint node IDs are deliberately absent from this form.
    bindings.update(lines)
    for name in lines:
        function = scope["q_"+name]
        if callable(function):
            function.definitions = bindings
    return {k[2:]: v for k, v in scope.items() if k.startswith("q_")}
