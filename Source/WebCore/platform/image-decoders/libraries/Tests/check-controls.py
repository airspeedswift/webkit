#!/usr/bin/env python3
# Copyright (C) 2026 Apple Inc. All rights reserved.
#
# Redistribution and use in source and binary forms, with or without
# modification, are permitted provided that the following conditions
# are met:
# 1. Redistributions of source code must retain the above copyright
#    notice, this list of conditions and the following disclaimer.
# 2. Redistributions in binary form must reproduce the above copyright
#    notice, this list of conditions and the following disclaimer in the
#    documentation and/or other materials provided with the distribution.
#
# THIS SOFTWARE IS PROVIDED BY APPLE INC. AND ITS CONTRIBUTORS ``AS IS''
# AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO,
# THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR
# PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL APPLE INC. OR ITS CONTRIBUTORS
# BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR
# CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF
# SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS
# INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN
# CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE)
# ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF

"""Re-check WebCoreImageCodecLibraries' negative controls (UNSAFETY.md, P, admission 5).

    check-controls.py --build <GTK build directory> [--results FILE] [--only SUBSTRING] [--jobs N] [--keep]

Each controls/NAME.swift is a stress program, and controls/NAME.patch removes ONE internal guarantee from a scratch copy of
the layer's sources (CLAIMS.md names the guarantee; the shipped sources are never touched and carry no test hook). The tool
compiles the layer fresh from the unpatched sources and from the patched copy, once at -Onone and once at -O, builds the
program against each, and requires:

  unpatched   the program exits 0 (and its stdout has `// unpatched-stdout:` when given);
  patched     the program dies by a signal on every one of `// repeat:` runs (the signals on `// patched:`, default
              SIGSEGV SIGBUS SIGABRT SIGILL SIGTRAP), or, for a guarantee whose removal cannot be made to crash, the
              program exits 0 with `// patched-stdout:` in its stdout (`// patched: exit 0`).

Headers of a program: `// Control:` (what is removed), `// Claim:` (CLAIMS.md ids), `// patch:` (a patch file in controls/,
default NAME.patch, so one patch can serve several programs), `// shim: X.c` (a C file in controls/support/ linked in),
`// env: K=V`, `// repeat: N`, `// builds: O` (only the -O build, for a guarantee the Debug build's own checks back up), `// patched: ...`, `// unpatched-stdout:`, `// patched-stdout:`. The program is compiled with
controls/support/helper.c (guard pages, fixtures encoded by the libraries, a child process for a trap) and controls/support/*.swift.
Patches are applied with `patch -p1 --fuzz=0` to a copy of the layer's *.swift files (paths a/Inflater.swift).
The exit status is 0 only when every control holds in both builds.
"""

import argparse
import concurrent.futures
import glob
import importlib.util
import os
import re
import resource
import shutil
import signal
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
LAYER = os.path.dirname(HERE)
CONTROLS = os.path.join(HERE, 'controls')
SUPPORT = os.path.join(CONTROLS, 'support')
DEFAULT_SIGNALS = 'SIGSEGV SIGBUS SIGABRT SIGILL SIGTRAP'

spec = importlib.util.spec_from_file_location('check_catalogue', os.path.join(HERE, 'check-catalogue.py'))
catalogue = importlib.util.module_from_spec(spec)
spec.loader.exec_module(catalogue)


def no_core():
    resource.setrlimit(resource.RLIMIT_CORE, (0, 0))


def header(path, key):
    return re.findall(r'^// %s: (.*)$' % re.escape(key), open(path).read(), re.M)


class Controls:
    def __init__(self, args):
        self.args = args
        self.build = os.path.abspath(args.build)
        self.tmp = tempfile.mkdtemp(prefix='controls-')
        self.flags = catalogue.layer_flags(self.build) + ['-strict-memory-safety', '-Werror', 'StrictMemorySafety']
        self.cache = os.path.join(self.tmp, 'mc')
        self.lines, self.failures = [], 0
        self.pool = concurrent.futures.ThreadPoolExecutor(max_workers=args.jobs)

    def swiftc(self, opt, extra, warn=False, timeout=1200):
        flags = self.flags + (['-Wwarning', 'StrictMemorySafety'] if warn else [])
        cmd = ['swiftc'] + flags + ['-module-cache-path', self.cache, opt] + extra
        return subprocess.run(cmd, cwd=self.build, capture_output=True, text=True, timeout=timeout)

    def record(self, ok, name, detail):
        if not ok:
            self.failures += 1
        self.lines.append('%s %s: %s' % ('PASS' if ok else 'FAIL', name, detail))
        print(self.lines[-1], flush=True)

    def patched_sources(self, patch, label):
        """A scratch copy of the layer's sources with `patch` applied; (directory, error)."""
        directory = os.path.join(self.tmp, 'src-%s-%s' % (os.path.basename(patch)[:-6] if patch else 'unpatched', label))
        os.makedirs(directory, exist_ok=True)
        for source in glob.glob(LAYER + '/*.swift'):
            shutil.copy(source, directory)
        if patch:
            r = subprocess.run(['patch', '-p1', '--fuzz=0', '-s', '-i', os.path.join(CONTROLS, patch)], cwd=directory, capture_output=True, text=True)
            if r.returncode != 0:
                return directory, 'patch does not apply: ' + (r.stdout + r.stderr)[-800:]
            changed = subprocess.run(['diff', '-rq', LAYER, directory], capture_output=True, text=True).stdout
            if not [l for l in changed.splitlines() if l.startswith('Files') and l.endswith('differ')]:
                return directory, 'patch changed nothing'
        return directory, None

    def build_layer(self, patch, label, opt):
        directory, error = self.patched_sources(patch, label)
        if error:
            return None, error
        out = os.path.join(self.tmp, 'layer-' + os.path.basename(directory))
        os.makedirs(out, exist_ok=True)
        sources = sorted(glob.glob(directory + '/*.swift'))
        r = self.swiftc(opt, ['-c', '-wmo', '-parse-as-library', '-module-name', 'WebCoreImageCodecLibraries', '-emit-module',
                              '-emit-module-path', out + '/WebCoreImageCodecLibraries.swiftmodule', '-o', out + '/layer.o'] + sources)
        return (out, None) if r.returncode == 0 else (None, 'layer failed to compile: ' + r.stderr[-1500:])

    def build_program(self, path, layer, label, opt):
        name = os.path.basename(path)[:-6]
        work = os.path.join(self.tmp, 'prog-%s-%s-%s' % (name, label, os.path.basename(layer)))
        os.makedirs(work, exist_ok=True)
        shutil.copy(path, work + '/main.swift')
        objects = []
        c = subprocess.run(['clang', '-c', '-O1', '-Wall', '-Werror', '-I', SUPPORT, SUPPORT + '/helper.c', '-o', work + '/helper.o'], capture_output=True, text=True)
        if c.returncode != 0:
            return None, 'helper build failed: ' + c.stderr[-1500:]
        objects.append(work + '/helper.o')
        for shim in header(path, 'shim'):
            c = subprocess.run(['clang', '-c', '-O1', '-Wall', '-Werror', os.path.join(SUPPORT, shim), '-o', work + '/shim.o'], capture_output=True, text=True)
            if c.returncode != 0:
                return None, 'shim build failed: ' + c.stderr[-1500:]
            objects.append(work + '/shim.o')
        extra = [work + '/main.swift'] + sorted(glob.glob(HERE + '/Support/*.swift')) + sorted(glob.glob(SUPPORT + '/*.swift')) + [layer + '/layer.o'] + objects
        r = self.swiftc(opt, ['-I', layer, '-import-objc-header', SUPPORT + '/helper.h', '-module-name', 'Program', '-o', work + '/prog'] + extra + catalogue.LIBS,
                        warn=True)
        return (work + '/prog', None) if r.returncode == 0 else (None, 'program failed to compile: ' + r.stderr[-1500:])

    def run(self, exe, path):
        env = dict(os.environ)
        for item in header(path, 'env'):
            key, value = item.split('=', 1)
            env[key] = value
        p = subprocess.run([exe], env=env, capture_output=True, text=True, timeout=120, preexec_fn=no_core)
        if p.returncode < 0:
            return signal.Signals(-p.returncode).name, p
        return 'exit %d' % p.returncode, p

    def check_unpatched(self, path, exe):
        outcome, p = self.run(exe, path)
        want = header(path, 'unpatched-stdout')
        ok = outcome == 'exit 0' and all(w in p.stdout for w in want)
        return ok, '%s %s' % (outcome, (p.stdout + p.stderr).strip()[:150].replace('\n', ' | '))

    def check_patched(self, path, exe):
        expected = (header(path, 'patched') or ['crash'])[0]
        repeat = int((header(path, 'repeat') or ['3'])[0])
        outcomes, ok, last = [], True, None
        for _ in range(repeat):
            outcome, p = self.run(exe, path)
            outcomes.append(outcome)
            last = p
            if expected == 'exit 0':
                ok = ok and outcome == 'exit 0' and all(w in p.stdout for w in header(path, 'patched-stdout'))
            else:
                allowed = (expected[len('crash'):].split() if expected.startswith('crash ') else DEFAULT_SIGNALS.split())
                ok = ok and outcome in allowed
        detail = ', '.join(outcomes) + ' (%s)' % expected
        if expected == 'exit 0':
            detail += ' ' + last.stdout.strip()[:150].replace('\n', ' | ')
        return ok, detail

    def check(self, path, label, opt, layers):
        name = os.path.basename(path)[:-6]
        patch = (header(path, 'patch') or [name + '.patch'])[0]
        title = 'controls/%s [%s]' % (name, label)
        clean, patched = layers[('', label)], layers[(patch, label)]
        if clean[0] is None:
            return False, title, clean[1]
        if patched[0] is None:
            return False, title, '%s: %s' % (patch, patched[1])
        exe_clean, error = self.build_program(path, clean[0], label, opt)
        if error:
            return False, title, 'unpatched: ' + error
        exe_patched, error = self.build_program(path, patched[0], label, opt)
        if error:
            return False, title, 'patched: ' + error
        ok1, d1 = self.check_unpatched(path, exe_clean)
        ok2, d2 = self.check_patched(path, exe_patched)
        return ok1 and ok2, title, 'unpatched: %s; patched (%s): %s' % (d1, patch, d2)

    def main(self):
        paths = [p for p in sorted(glob.glob(CONTROLS + '/*.swift')) if not self.args.only or self.args.only in p]
        builds = [('debug', '-Onone'), ('O', '-O')]
        patches = sorted({(header(p, 'patch') or [os.path.basename(p)[:-6] + '.patch'])[0] for p in paths} | {''})
        futures = {(patch, label): self.pool.submit(self.build_layer, patch, label, opt) for patch in patches for label, opt in builds}
        layers = {key: f.result() for key, f in futures.items()}
        checks = [self.pool.submit(self.check, p, label, opt, layers) for p in paths for label, opt in builds
                  if label in (header(p, 'builds') or ['debug O'])[0].split()]
        for f in checks:
            self.record(*f.result())
        results = self.args.results
        if results:
            open(results, 'w').write('\n'.join(self.lines) + '\n%d failures\n' % self.failures)
        if not self.args.keep:
            shutil.rmtree(self.tmp, ignore_errors=True)
        print('%d checks, %d failures' % (len(self.lines), self.failures))
        return 1 if self.failures else 0


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--build', required=True, help='a GTK build directory whose build.ninja names the layer target')
    parser.add_argument('--results', help='write each control\'s outcome here')
    parser.add_argument('--only', help='run only the controls whose path contains this')
    parser.add_argument('--jobs', type=int, default=6)
    parser.add_argument('--keep', action='store_true')
    sys.exit(Controls(parser.parse_args()).main())


if __name__ == '__main__':
    main()
