"""Check production Dart import/export and Android Kotlin type references.

Run from the repo root. Pass a Git revision to inspect its sources instead.
"""
from collections import defaultdict
from pathlib import Path
import posixpath
import re
import subprocess
import sys


def sources(folder, suffix):
    if len(sys.argv) == 1:
        return {str(p): p.read_text() for p in Path(folder).rglob('*' + suffix)}
    revision = sys.argv[1]
    paths = subprocess.check_output(
        ['git', 'ls-tree', '-r', '--name-only', revision, '--', folder], text=True
    )
    return {p: subprocess.check_output(['git', 'show', revision + ':' + p], text=True)
            for p in paths.splitlines() if p.endswith(suffix)}


def components(graph):
    """Report mutually reachable groups with two or more vertices."""
    def reachable(source):
        seen = set()
        pending = [source]
        while pending:
            node = pending.pop()
            if node not in seen:
                seen.add(node)
                pending.extend(graph.get(node, ()))
        return seen

    paths = {source: reachable(source) for source in graph}
    groups = {tuple(sorted(node for node in targets if source in paths.get(node, ())))
              for source, targets in paths.items()}
    return sorted(group for group in groups if len(group) > 1)


dart = sources('lib', '.dart')
files = defaultdict(set)
directives = 0
parts = 0
part_membership = 0
modules = defaultdict(set)
for path, source in dart.items():
    parts += len(re.findall(r'^part\s+[\x22\x27]', source, re.M))
    part_membership += len(re.findall(r'^part of\s+', source, re.M))
    for uri in re.findall(r'''^\s*(?:import|export)\s+['"]([^'"]+)''', source, re.M):
        if uri.startswith('package:deepseek_glass/'):
            target = 'lib/' + uri.split('/', 1)[1]
        elif ':' in uri:
            continue
        else:
            target = posixpath.normpath(posixpath.join(posixpath.dirname(path), uri))
        if target not in dart:
            raise ValueError(f'Unresolved local dependency {path} -> {target}')
        directives += 1
        files[path].add(target)
        owner, dependency = path.split('/')[1], target.split('/')[1]
        if owner != dependency:
            modules[owner].add(dependency)

# Local top-level names can differ from filenames, e.g. WavCapture in VoiceAudio.
kotlin = sources('platform/android/kotlin', '.kt')
types = {name: path for path, source in kotlin.items()
         for name in re.findall(r'^(?:(?:internal|public|private|data|sealed|enum|open|abstract) +)*(?:class|object|interface) +(\w+)', source, re.M)}
native = defaultdict(set)
for path, source in kotlin.items():
    code = re.sub(r'//[^\n]*|/\*.*?\*/|"(?:\\.|[^"\\])*"', '', source, flags=re.S)
    for name in set(re.findall(r'\b\w+\b', code)) & types.keys():
        if types[name] != path:
            native[Path(path).name].add(Path(types[name]).name)

print(f"app.dart: {len(dart['lib/app.dart'].splitlines())} lines, {len(files['lib/app.dart'])} direct local dependencies")
edges = sum(map(len, files.values()))
print(f"Dart: {len(dart)} files, {edges} distinct import/export edges")
print(f"{directives} local import/export directives + {parts} part inclusions = {directives + parts}")
print(f"Distinct edges including part and part of membership: {edges + parts + part_membership}")
failed = False
for label, graph in [('Dart files', files), ('Dart modules', modules), ('Kotlin files', native)]:
    cycles = components(graph)
    print(f'{label} SCCs: {cycles}')
    failed |= bool(cycles)
for graph in [modules, native]:
    for source, targets in sorted(graph.items()):
        print(source, '->', ', '.join(sorted(targets)))
sys.exit(int(failed))
