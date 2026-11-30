"""Check the Android REST calls against the committed OpenAPI operations."""

import json
import re
from pathlib import Path

import tree_sitter_dart
from tree_sitter import Language, Parser, Query, QueryCursor

DART = Language(tree_sitter_dart.language())
PARSER = Parser(DART)
ARGUMENTS = Query(DART, "(arguments) @args")
DIO_RECEIVERS = Query(DART, '((identifier) @dio (#eq? @dio "_dio"))')
HTTP_CALL = re.compile(
    rb"\s*\.\s*(get|post|put|patch|delete|head)\s*(?:<[^()]*>)?\s*\(\s*"
)
CONTACTS = Path(
    "frontend/lib/features/contacts/infrastructure/dio_contact_repository.dart"
)
KNOWN_GAP = (CONTACTS, "GET", "/api/v1/users")


def literal(node):
    if node.type != "string_literal":
        raise ValueError(f"Expected a literal REST path, found {node.text.decode()}")
    return normalize(node.text.decode()[1:-1])


def normalize(path):
    # Each Dart interpolation occupies one complete path segment.
    return "/".join(
        "{}" if re.fullmatch(r"\$\w+|\$\{[^}]+\}", part) else part
        for part in path.split("/")
    )


def method_name(node):
    while node and node.type != "function_body":
        node = node.parent
    signature = node.prev_named_sibling if node else None
    if signature and signature.type == "method_signature":
        name = signature.named_children[0].child_by_field_name("name")
        if name:
            return name.text
    return None


def operations(file, source):
    root = PARSER.parse(source).root_node
    for args in QueryCursor(ARGUMENTS).captures(root).get("args", []):
        part = args.parent
        if part.type != "argument_part" or part.parent.type != "selector":
            continue
        target = part.parent.prev_named_sibling
        if target is None:
            continue
        callee = target.text.decode()
        named = {
            arg.named_children[0].text.decode().rstrip(":"): arg.named_children[-1]
            for arg in args.named_children
            if arg.type == "named_argument"
        }
        if callee == "ApiRequest":
            method = named["method"].text.decode().removeprefix(".").upper()
            path = named["path"]
            if (
                file == CONTACTS
                and path.text == b"path"
                and method == "GET"
                and method_name(args) == b"_profile"
            ):
                # Both callers of _profile supply their path as the first argument.
                continue
            yield method, literal(path)
        elif file == CONTACTS and callee == "_profile":
            yield "GET", literal(args.named_children[0].named_children[0])

    # A single positional argument after a generic method can also parse as a
    # comparison in unresolved Dart syntax. Read the receiver and HTTP verb
    # immediately before the URI literal for both tree shapes.
    for receiver in QueryCursor(DIO_RECEIVERS).captures(root).get("dio", []):
        call = HTTP_CALL.match(source, receiver.end_byte)
        if call:
            path = root.descendant_for_byte_range(call.end(), call.end() + 1)
            while (
                path.parent
                and path.parent.start_byte == call.end()
                and path.type != "string_literal"
            ):
                path = path.parent
            yield call[1].decode().upper(), literal(path)


def check(files, schema):
    published = {
        (method.upper(), re.sub(r"\{[^}/]+\}", "{}", path))
        for path, methods in schema["paths"].items()
        for method in methods
    }
    missing = set()
    checked = 0
    for file in files:
        source = file.read_bytes()
        if b"ApiRequest" not in source and b"_dio" not in source:
            continue
        for method, path in operations(file, source):
            checked += 1
            if (method, path) not in published:
                missing.add((file, method, path))
    if not checked:
        raise ValueError("No client REST calls found")
    return checked, missing


if __name__ == "__main__":
    schema = json.loads(Path("backend/openapi.json").read_text())
    count, missing = check(Path("frontend/lib").rglob("*.dart"), schema)
    print(f"Checked {count} Android REST call sites against OpenAPI.")
    for file, method, path in sorted(missing):
        print(f"{file}: {method} {path} is absent from OpenAPI")
    if KNOWN_GAP in missing:
        print("Known contact discovery gap tracked in frontend/docs/STATUS.md.")
    else:
        raise SystemExit("Contact discovery baseline is stale. Remove its exception.")
    if missing - {KNOWN_GAP}:
        raise SystemExit("New Android/server contract mismatch")
