#!/usr/bin/env python3
"""Writes the manifest that builds ios/Core against the concord submodule: ios_core_manifest.py <out dir>

Cargo reads profiles and patches from the root package only, so both are copied from concord's.

The crates come from <out dir>/concord: links to the submodule's files, but for those ios/Core/patches changes, which
are written out with the patches applied in the order of their names. <out dir>/jaq-json is the crate concord runs jq
with, from Cargo's registry, with the patches of its own folder.
"""
import glob
import os
import re
import shutil
import subprocess
import sys
import tempfile

root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
concord = os.path.join(root, 'concord')
out = os.path.abspath(sys.argv[1])
os.makedirs(out, exist_ok=True)
rel = os.path.relpath(concord, out)
tree = os.path.join(out, 'concord')
patches = os.path.join(root, 'ios/Core/patches')


def patched(source, series):
    """The files the patches in `series` change, as they leave them, by path; each patch must apply as written."""
    text = ''.join(open(patch).read() for patch in series)
    paths = sorted(set(re.findall(r'(?m)^\+\+\+ b/(.+)$', text)))
    with tempfile.TemporaryDirectory() as work:
        for path in paths:
            os.makedirs(os.path.dirname(os.path.join(work, path)), exist_ok=True)
            shutil.copyfile(os.path.join(source, path), os.path.join(work, path))
        for patch in series:
            done = subprocess.run(['git', 'apply', patch], cwd=work, capture_output=True, text=True)
            if done.returncode:
                sys.exit(f'{os.path.relpath(patch, root)} no longer applies:\n{done.stderr}')
        return {path: open(os.path.join(work, path)).read() for path in paths}


changes = patched(concord, sorted(glob.glob(os.path.join(patches, '*.patch'))))


def write(path, text):
    """Leaves a file that says so already alone: Cargo rebuilds by the time a file was written."""
    if os.path.islink(path):
        os.unlink(path)
    if not os.path.exists(path) or open(path).read() != text:
        with open(path, 'w') as file:
            file.write(text)


def mirror(path=''):
    here, there = os.path.join(concord, path), os.path.join(tree, path)
    if os.path.islink(there):
        os.unlink(there)
    os.makedirs(there, exist_ok=True)
    names = set(os.listdir(here)) - {'.git', 'target'}
    for name in set(os.listdir(there)) - names:
        os.unlink(os.path.join(there, name))
    for name in names:
        inner = os.path.join(path, name)
        link = os.path.join(there, name)
        if inner in changes:
            write(link, changes[inner])
        elif any(changed.startswith(f'{inner}/') for changed in changes):
            mirror(inner)
        elif not os.path.islink(link):
            if os.path.isdir(link):
                shutil.rmtree(link)
            elif os.path.exists(link):
                os.unlink(link)
            os.symlink(os.path.relpath(os.path.join(here, name), there), link)


mirror()

with open(os.path.join(concord, 'Cargo.lock')) as file:
    jaq = 'jaq-json-' + re.search(r'name = "jaq-json"\nversion = "(.+)"', file.read())[1]
home = os.environ.get('CARGO_HOME') or os.path.expanduser('~/.cargo')
downloaded = os.path.join(home, 'registry/src/*', jaq)
if not glob.glob(downloaded):
    # From concord/, whose toolchain file applies to the directory cargo runs in.
    subprocess.run(['cargo', 'fetch', '--locked'], cwd=concord, check=True)
crate = glob.glob(downloaded)[0]
changed = patched(crate, sorted(glob.glob(os.path.join(patches, 'jaq-json/*.patch'))))
for folder, _, names in os.walk(crate):
    for name in names:
        path = os.path.relpath(os.path.join(folder, name), crate)
        if path != 'Cargo.toml' and not path.startswith('src/'):
            continue
        os.makedirs(os.path.dirname(os.path.join(out, 'jaq-json', path)), exist_ok=True)
        with open(os.path.join(folder, name)) as file:
            write(os.path.join(out, 'jaq-json', path), changed.get(path) or file.read())

with open(os.path.join(concord, 'Cargo.toml')) as file:
    workspace = file.read()
with open(os.path.join(concord, 'bins/ios/Cargo.toml')) as file:
    ios = file.read()

tables = re.split(r'(?m)^(?=\[)', workspace)
kept = ''.join(t for t in tables if re.match(r'\[(profile|patch)\b', t))
kept = re.sub(r'path = "(vendor/[^"]+)"', lambda m: f'path = "{rel}/{m[1]}"', kept)
kept = kept.replace('[patch.crates-io]\n', '[patch.crates-io]\njaq-json = { path = "jaq-json" }\n')
shared = dict(re.findall(r'(?m)^([\w-]+) = (.+)$', next(t for t in tables if t.startswith('[workspace.dependencies]'))))


def dependency(line):
    match = re.match(r'([\w-]+) = \{ workspace = true(?:, features = \[(.*?)\])? \}', line)
    if not match:
        return line
    name, extra = match.groups()
    extra = f'"script"{", " + extra if extra else ""}' if name == 'concord-engine' else extra
    spec = shared[name]
    if spec.startswith('"'):
        spec = f'{{ version = {spec} }}'
    spec = re.sub(r'path = "([^"]+)"', lambda m: f'path = "concord/{m[1]}"', spec)
    if extra:
        found = re.search(r'features = \[(.*?)\]', spec)
        if found:
            spec = spec.replace(found[0], f'features = [{found[1]}, {extra}]')
        else:
            spec = spec[:-1].rstrip() + f', features = [{extra}] }}'
    return f'{name} = {spec}'


wanted = [t for t in re.split(r'(?m)^(?=\[)', ios) if re.match(r'\[(dependencies|target)', t)]
body = '\n'.join(dependency(line) for t in wanted for line in t.splitlines())
# rquickjs ships no bindings for iOS; concord asks for generated ones on Android the same way.
body += '\n\n[target.\'cfg(target_os = "ios")\'.dependencies.rquickjs]\n' + (
    f'version = {re.search(r"version = (\S+?),", shared["rquickjs"])[1]}\ndefault-features = false\nfeatures = ["bindgen"]'
)
source = os.path.relpath(os.path.join(root, 'ios/Core/lib.rs'), out)
with open(os.path.join(out, 'Cargo.toml'), 'w') as file:
    file.write(
        '[package]\nname = "concord-ios-app"\nversion = "0.1.0"\nedition = "2024"\npublish = false\n\n'
        f'[lib]\nname = "concord_ios"\npath = "{source}"\ncrate-type = ["staticlib"]\n\n'
        f'[workspace]\nexclude = ["concord", "jaq-json"]\n\n{body}\n\n{kept}'
    )
shutil.copy(os.path.join(concord, 'Cargo.lock'), os.path.join(out, 'Cargo.lock'))
