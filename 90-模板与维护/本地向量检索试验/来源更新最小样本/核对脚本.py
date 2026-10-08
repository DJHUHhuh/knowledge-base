"""KB-SOURCE-UPDATE-CHECK-01 v1: frozen fictional fixtures, one six-case run.
No production module import, no model/build/retrieve, no child process.
"""
import ast
import builtins
import copy
import encodings.utf_8_sig
import json
import os
import re
import sys
import time

TASK = "KB-SOURCE-UPDATE-CHECK-01 v1"
PRODUCTION = r"E:\.openclaw\kb-vector-lab\KB-LOCAL-VECTOR-01\B-SAMPLE-01\retrieval.py"
SAMPLE = r"E:\.openclaw\zjj知识库\01知识库\90-模板与维护\本地向量检索试验\来源更新最小样本\演练样本.md"
TARGETS = ("BoundaryError", "status_of", "read_scope", "parents", "indexed_state")
DISK_EVENTS = []
IO_EVENTS = []
READ_EVENTS = []
FILES = {}
SNAPSHOT = None
MEM_SOURCE = "memory://TEST/S1"
MEM_BASE = "memory://TEST/index"
EXPECTED = (
    ("C01", "PASS"), ("C02", "INDEX_STALE_SOURCE_TEXT"),
    ("C03", "INDEX_STALE_STRUCTURE"), ("C04", "AUTHORIZATION_REVOKED:S1"),
    ("C05", "SOURCE_STATUS_INVALID:S1"), ("C06", "PASS"),
)


def audit(event, args):
    if event == "open":
        path, mode, flags = args
        if path not in (PRODUCTION, SAMPLE) or mode != "r" or flags & 0x703:
            raise RuntimeError("UNEXPECTED_DISK_OPEN:" + str(path))
        DISK_EVENTS.append({"operation": "read", "path": path})
    if (event.startswith(("socket.", "subprocess.", "ctypes."))
            or event in {"os.system", "os.fork", "os.posix_spawn", "os.spawn",
                         "os.listdir", "os.scandir", "os.remove", "os.rename",
                         "os.mkdir", "os.rmdir", "os.link", "os.symlink", "os.chdir"}):
        raise RuntimeError("DISALLOWED_EVENT:" + event)
    if event == "import":
        raise RuntimeError("LATE_IMPORT_DENIED:" + str(args[0]))


def read_allowed(path):
    with open(path, "r", encoding="utf-8-sig") as stream:
        return stream.read()


class MemoryPath:
    def __init__(self, name):
        self.name = name

    def __str__(self):
        return self.name

    def __truediv__(self, leaf):
        if self.name != MEM_BASE or leaf not in ("chunks.json", "vectors.npy"):
            raise RuntimeError("UNMAPPED_JOIN")
        return MemoryPath(self.name + "/" + leaf)

    def is_file(self):
        if self.name not in FILES:
            raise RuntimeError("UNMAPPED_EXISTS:" + self.name)
        IO_EVENTS.append({"operation": "exists", "path": self.name})
        return True

    def read_text(self, encoding):
        if self.name not in FILES or not isinstance(FILES[self.name], str):
            raise RuntimeError("UNMAPPED_TEXT:" + self.name)
        if encoding != "utf-8-sig":
            raise RuntimeError("UNEXPECTED_ENCODING")
        IO_EVENTS.append({"operation": "read_text", "path": self.name})
        return FILES[self.name]


def memory_json(path):
    if str(path) != MEM_BASE + "/chunks.json":
        raise RuntimeError("UNMAPPED_JSON:" + str(path))
    IO_EVENTS.append({"operation": "read_json", "path": str(path)})
    return copy.deepcopy(SNAPSHOT)


def extract_definitions(text):
    tree = ast.parse(text, filename=PRODUCTION)
    selected = []
    for name in TARGETS:
        found = [n for n in tree.body
                 if isinstance(n, (ast.ClassDef, ast.FunctionDef, ast.AsyncFunctionDef))
                 and n.name == name]
        if len(found) != 1:
            raise RuntimeError("UNEXPECTED_DEFINITION:" + name)
        node = found[0]
        if node.decorator_list or getattr(node, "type_params", []):
            raise RuntimeError("DECORATED_OR_GENERIC_DEFINITION:" + name)
        if name == "BoundaryError":
            if (not isinstance(node, ast.ClassDef) or len(node.bases) != 1
                    or not isinstance(node.bases[0], ast.Name)
                    or node.bases[0].id != "RuntimeError" or node.keywords
                    or len(node.body) != 1 or not isinstance(node.body[0], ast.Pass)):
                raise RuntimeError("UNEXPECTED_BOUNDARY_CLASS")
        elif not isinstance(node, ast.FunctionDef):
            raise RuntimeError("EXPECTED_SYNC_FUNCTION:" + name)
        else:
            signatures = {
                "status_of": (["text"], []),
                "read_scope": (["revoked", "inject"], ["()", "None"]),
                "parents": (["current"], []),
                "indexed_state": (["current", "simulated_missing"], ["False"]),
            }
            names, defaults = signatures[name]
            args = node.args
            if ([x.arg for x in args.args] != names or args.posonlyargs
                    or args.kwonlyargs or args.vararg or args.kwarg
                    or [ast.unparse(x) for x in args.defaults] != defaults
                    or node.returns or any(x.annotation for x in args.args)):
                raise RuntimeError("UNEXPECTED_SIGNATURE:" + name)
            denied = (ast.Import, ast.ImportFrom, ast.Global, ast.Nonlocal,
                      ast.AsyncFunctionDef, ast.ClassDef, ast.With, ast.AsyncWith,
                      ast.Lambda)
            for sub in ast.walk(node):
                if isinstance(sub, denied):
                    raise RuntimeError("UNEXPECTED_AST_NODE:" + name)
                if isinstance(sub, ast.FunctionDef) and sub is not node:
                    raise RuntimeError("NESTED_FUNCTION:" + name)
                if isinstance(sub, ast.Attribute) and sub.attr.startswith("__"):
                    raise RuntimeError("DUNDER_ACCESS:" + name)
        selected.append(node)
    safe_names = ("RuntimeError", "ValueError", "len", "str", "enumerate",
                  "range", "zip", "bool")
    namespace = {k: getattr(builtins, k) for k in safe_names}
    namespace["__build_class__"] = builtins.__build_class__
    env = {
        "__builtins__": namespace, "__name__": "fictional_checks_only", "re": re,
        "NAVIGATION": [MemoryPath("memory://TEST/NAV-A"), MemoryPath("memory://TEST/NAV-B")],
        "SOURCES": [MemoryPath(MEM_SOURCE)], "READ_EVENTS": READ_EVENTS,
        "BASE": MemoryPath(MEM_BASE), "load_json": memory_json, "TASK": TASK,
    }
    # Only original selected AST nodes; no edits, imports or top-level initialization.
    module = ast.Module(body=selected, type_ignores=[])
    exec(compile(module, PRODUCTION + ":selected-definitions", "exec"), env)
    return env, {n.name: [n.lineno, n.end_lineno] for n in selected}


def block(document, name):
    pattern = r"^\x60{4}text " + re.escape(name) + r"\n(.*?)\n\x60{4}$"
    hits = re.findall(pattern, document, flags=re.MULTILINE | re.DOTALL)
    if len(hits) != 1:
        raise RuntimeError("FIXTURE_BLOCK_COUNT:" + name)
    return hits[0]


def manual_snapshot(source, people):
    # Independently fixed expected parents, never generated by parents() or build().
    return {
        "task": TASK,
        "sources": {"S1": {"path": MEM_SOURCE, "text": source}},
        "parents": [
            {"id": "S1:P001", "source": "S1", "path": MEM_SOURCE,
             "start": 12, "end": 13, "heading": " / 第一章确认人数",
             "text": "第一章确认人数\n虚构演练：执行前须由" + people + "人确认。"},
            {"id": "S1:P002", "source": "S1", "path": MEM_SOURCE,
             "start": 14, "end": 15, "heading": " / 第二章记录要求",
             "text": "第二章记录要求\n记录项目：日期、操作者、结果。"},
        ],
    }


def main():
    global SNAPSHOT
    if sys.argv[1:] != ["--run-single"]:
        raise RuntimeError("REQUIRES_SINGLE_AUTHORIZED_RUN")
    # Standard-library imports above precede the strict task-file audit.
    sys.addaudithook(audit)
    started = time.monotonic()
    definition_text = read_allowed(PRODUCTION)
    document = read_allowed(SAMPLE).replace("\r\n", "\n")
    sources = {key: block(document, key) for key in ("S1-V1", "S1-V2", "NAV-A", "NAV-B")}
    v1, v2 = sources["S1-V1"], sources["S1-V2"]
    if (v1.count("由1人") != 1 or v1.replace("由1人", "由2人") != v2
            or len(v1.splitlines()) != 16 or v1.splitlines()[10] != "```text"
            or v1.splitlines()[-1] != "```"):
        raise RuntimeError("FIXTURE_FREEZE_MISMATCH")
    if v1.splitlines()[12] != "虚构演练：执行前须由1人确认。":
        raise RuntimeError("FIXTURE_CONTENT_MISMATCH")
    env, definitions = extract_definitions(definition_text)
    snapshot_v1 = manual_snapshot(v1, "1")
    snapshot_v2 = manual_snapshot(v2, "2")
    outcomes = []
    for cid, expected in EXPECTED:
        if time.monotonic() - started >= 20:
            raise RuntimeError("INTERNAL_DEADLINE")
        IO_EVENTS.clear()
        READ_EVENTS.clear()
        FILES.clear()
        FILES.update({
            "memory://TEST/NAV-A": sources["NAV-A"],
            "memory://TEST/NAV-B": sources["NAV-B"],
            MEM_SOURCE: v2 if cid in ("C02", "C06") else v1,
            MEM_BASE + "/chunks.json": None, MEM_BASE + "/vectors.npy": None,
        })
        SNAPSHOT = copy.deepcopy(snapshot_v2 if cid == "C06" else snapshot_v1)
        if cid == "C03":
            SNAPSHOT["parents"][0]["end"] = 14
        if cid == "C05":
            FILES[MEM_SOURCE] = v1.replace("status: draft", "status: archived", 1)
        actual = "PASS"
        returned = None
        try:
            current = env["read_scope"](revoked=("S1",) if cid == "C04" else ())
            returned = env["indexed_state"](current)
        except env["BoundaryError"] as error:
            actual = str(error)
        invariant = (not IO_EVENTS and not READ_EVENTS) if cid == "C04" else True
        if cid == "C05":
            invariant = invariant and not any("/index/" in e["path"] for e in IO_EVENTS)
        if cid in ("C01", "C06"):
            invariant = invariant and returned == SNAPSHOT
        passed = actual == expected and invariant
        outcomes.append({"case": cid, "expected": expected, "actual": actual,
                         "pass": passed, "io_events": list(IO_EVENTS),
                         "read_events": list(READ_EVENTS)})
        if not passed:
            break
    summary = {
        "task": TASK, "fixture": "FIXTURE-01", "test_launches": 1,
        "worker_pid": os.getpid(), "worker_parent_pid": os.getppid(),
        "all_passed": len(outcomes) == 6 and all(x["pass"] for x in outcomes),
        "definitions_original_lines": definitions, "checks": outcomes,
        "disk_reads_after_audit": DISK_EVENTS,
        "disk_writes": 0, "real_source_index_reads": 0,
        "model_calls": 0, "retrieve_calls": 0, "build_calls": 0,
        "worker_process_spawns": 0,
        "worker_elapsed_seconds": time.monotonic() - started,
        "limits": "In-memory fixtures; audit is not full OS isolation; no real update/rebuild/use authorization.",
    }
    print(json.dumps(summary, ensure_ascii=False), flush=True)
    return 0 if summary["all_passed"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
