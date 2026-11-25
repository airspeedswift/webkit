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
# THE POSSIBILITY OF SUCH DAMAGE.

"""Re-check WebCoreImageCodecLibraries' misuse catalogue (UNSAFETY.md, P, admission 4).

    check-catalogue.py --build <GTK build directory> [--results FILE] [--only SUBSTRING] [--keep]

Compiles the layer from this tree's sources with the build's own Swift flags for the layer (read from the build
directory's build.ninja) plus -strict-memory-safety -Werror StrictMemorySafety, once without optimisation (the Debug
flags) and once with -O (the Release flags), then checks:

  misuse/*.swift  each FAILS to compile against the layer module, and the compiler's errors contain the substring
                  on the file's `// expected-error:` line (failing for another reason is a failure of the tool's run);
  good/*.swift    each compiles (the positive controls);
  traps/*.swift   each is built into a program (with `// shim: X.c` linked in, which stands in for a library that
                  lies) and run with `// env: K=V`: it must die by SIGILL or SIGTRAP (or the signals on its
                  `// expect-signal:` line) with `// expect-stderr:` in its stderr (Debug build; `expect-stderr-always:` in both builds, since
                  -O prints no precondition message), in the Debug build and in the -O build alike;
  clean/*.swift   each is built and run the same way and must exit 0.

When the build has built the layer module (Source/WebCore/platform/image-decoders/libraries/*.swiftmodule), misuse and
good files are checked against that module as well. The actual errors go to the results file; the exit status is 0
only when every check holds.
"""

import argparse
import glob
import os
import re
import shlex
import shutil
import signal
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
LAYER = os.path.dirname(HERE)
LIBS = ['-lwebp', '-lwebpdemux', '-lavif', '-ljxl', '-llcms2', '-lz']
DROP_WITH_VALUE = {'-emit-module-path', '-module-link-name', '-module-cache-path', '-module-name'}
DROP = {'-emit-module', '-static', '-incremental', '-color-diagnostics', '-track-system-dependencies', '-parse-as-library',
        '-Onone', '-O', '-Osize', '-Ounchecked', '-wmo', '-whole-module-optimization'}


def layer_flags(build):
    """The build's Swift flags for the layer target: its edge's FLAGS and INCLUDES in build.ninja."""
    text = open(os.path.join(build, 'build.ninja')).read()
    start = text.index('build Source/WebCore/platform/image-decoders/libraries/WebCoreImageCodecLibraries.swiftmodule')
    edge = text[start:text.index('\n\n', start)]
    tokens = []
    for key in ('FLAGS', 'INCLUDES'):
        match = re.search(r'^  %s = (.*)$' % key, edge, re.M)
        tokens += shlex.split(match.group(1))
    flags, skip = [], False
    for token in tokens:
        if skip:
            skip = False
        elif token in DROP_WITH_VALUE:
            skip = True
        elif token in DROP or token.startswith('--'):
            continue
        else:
            flags.append(token)
    return flags


class Run:
    def __init__(self, args):
        self.args = args
        self.build = os.path.abspath(args.build)
        self.tmp = tempfile.mkdtemp(prefix='catalogue-')
        self.flags = layer_flags(self.build) + ['-strict-memory-safety', '-Werror', 'StrictMemorySafety']
        self.cache = os.path.join(self.tmp, 'mc')
        self.lines, self.failures = [], 0

    def swiftc(self, opt, extra, timeout=900):
        cmd = ['swiftc'] + self.flags + ['-module-cache-path', self.cache, opt] + extra
        return subprocess.run(cmd, cwd=self.build, capture_output=True, text=True, timeout=timeout)

    def record(self, ok, name, detail):
        if not ok:
            self.failures += 1
        self.lines.append('%s %s: %s' % ('PASS' if ok else 'FAIL', name, detail))
        print(self.lines[-1], flush=True)

    def build_layer(self, label, opt):
        out = os.path.join(self.tmp, 'layer-' + label)
        os.makedirs(out)
        sources = sorted(glob.glob(os.path.join(LAYER, '*.swift')))
        r = self.swiftc(opt, ['-c', '-wmo', '-parse-as-library', '-module-name', 'WebCoreImageCodecLibraries', '-emit-module',
                              '-emit-module-path', out + '/WebCoreImageCodecLibraries.swiftmodule', '-o', out + '/layer.o'] + sources)
        self.record(r.returncode == 0, 'layer (%s)' % label, 'compiled %d sources' % len(sources) if r.returncode == 0 else r.stderr[-2000:])
        return out if r.returncode == 0 else None

    def modules(self, fresh):
        mods = [('fresh-debug', fresh)] if fresh else []
        built = os.path.join(self.build, 'Source/WebCore/platform/image-decoders/libraries')
        if glob.glob(built + '/*.swiftmodule'):
            mods.append(('built', built))
        return mods

    def header(self, path, key):
        found = re.findall(r'^// %s: (.*)$' % re.escape(key), open(path).read(), re.M)
        return found

    def selected(self, path):
        return not self.args.only or self.args.only in path

    def misuse(self, mods):
        for path in sorted(glob.glob(HERE + '/misuse/*.swift')):
            if not self.selected(path):
                continue
            name = 'misuse/' + os.path.basename(path)
            expected = self.header(path, 'expected-error')
            if len(expected) != 1:
                self.record(False, name, 'no single expected-error line')
                continue
            for label, mod in mods:
                r = self.swiftc('-Onone', ['-c', '-parse-as-library', '-I', mod, '-o', self.tmp + '/x.o', path])
                errors = [l for l in r.stderr.splitlines() if 'error:' in l]
                if r.returncode == 0:
                    self.record(False, '%s [%s]' % (name, label), 'HOLE: compiled')
                elif any(expected[0] in l for l in errors):
                    self.record(True, '%s [%s]' % (name, label), next(l for l in errors if expected[0] in l).split(' error: ', 1)[-1])
                else:
                    self.record(False, '%s [%s]' % (name, label), 'failed for another reason; expected %r, got %s' % (expected[0], '; '.join(e.split(' error: ', 1)[-1] for e in errors[:3])))

    def good(self, mods):
        for path in sorted(glob.glob(HERE + '/good/*.swift')):
            if not self.selected(path):
                continue
            for label, mod in mods:
                r = self.swiftc('-Onone', ['-c', '-parse-as-library', '-I', mod, '-o', self.tmp + '/x.o', path])
                self.record(r.returncode == 0, 'good/%s [%s]' % (os.path.basename(path), label), 'compiled' if r.returncode == 0 else r.stderr[-1500:])

    def program(self, path, label, opt, mod, layer_obj):
        name = os.path.basename(path)[:-6]
        work = os.path.join(self.tmp, 'prog-%s-%s' % (label, name))
        os.makedirs(work)
        shutil.copy(path, work + '/main.swift')
        extra = [work + '/main.swift'] + sorted(glob.glob(HERE + '/Support/*.swift')) + [layer_obj]
        shim = self.header(path, 'shim')
        if shim:
            c = subprocess.run(['clang', '-c', '-O1', '-Wall', '-Werror', os.path.join(HERE, 'traps/shims', shim[0]), '-o', work + '/shim.o'], capture_output=True, text=True)
            if c.returncode != 0:
                return None, 'shim build failed: ' + c.stderr[-1500:]
            extra.append(work + '/shim.o')
        exe = work + '/prog'
        r = self.swiftc(opt, ['-I', mod, '-module-name', 'Program', '-o', exe] + extra + LIBS)
        if r.returncode != 0:
            return None, 'build failed: ' + r.stderr[-1500:]
        env = dict(os.environ)
        for item in self.header(path, 'env'):
            key, value = item.split('=', 1)
            env[key] = value
        p = subprocess.run([exe], env=env, capture_output=True, text=True, timeout=60)
        return p, ''

    def programs(self, builds):
        for kind in ('traps', 'clean'):
            for path in sorted(glob.glob('%s/%s/*.swift' % (HERE, kind))):
                if not self.selected(path):
                    continue
                for label, (opt, mod, obj) in builds.items():
                    name = '%s/%s [%s]' % (kind, os.path.basename(path), label)
                    p, why = self.program(path, label, opt, mod, obj)
                    if p is None:
                        self.record(False, name, why)
                        continue
                    lines = [l for l in p.stderr.splitlines() if 'Fatal error' in l or 'Simultaneous' in l or 'Precondition' in l]
                    stderr = lines[0] if lines else (p.stderr.strip().splitlines() or [''])[0]
                    if kind == 'clean':
                        self.record(p.returncode == 0, name, 'exit %d %s' % (p.returncode, (p.stdout + p.stderr).strip()[:200]))
                        continue
                    allowed = (self.header(path, 'expect-signal') or ['SIGILL SIGTRAP'])[0].split()
                    died = -p.returncode if p.returncode < 0 else 0
                    sig = signal.Signals(died).name if died else None
                    # A precondition's message is not printed by the -O build, so `expect-stderr` is checked in the Debug
                    # build only; `expect-stderr-always` (a runtime or fatalError message) in both.
                    want = self.header(path, 'expect-stderr-always') + (self.header(path, 'expect-stderr') if label == 'debug' else [])
                    ok = sig in allowed and all(w in p.stderr for w in want)
                    self.record(ok, name, '%s, stderr: %s' % (sig or 'exit %d (no trap)' % p.returncode, stderr[:200]))

    def finish(self):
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
    parser.add_argument('--results', help='write each check\'s outcome and the actual errors here')
    parser.add_argument('--only', help='run only the files whose path contains this')
    parser.add_argument('--keep', action='store_true')
    run = Run(parser.parse_args())
    fresh = run.build_layer('debug', '-Onone')
    optimised = run.build_layer('O', '-O')
    mods = run.modules(fresh)
    run.misuse(mods)
    run.good(mods)
    builds = {}
    if fresh:
        builds['debug'] = ('-Onone', fresh, fresh + '/layer.o')
    if optimised:
        builds['O'] = ('-O', optimised, optimised + '/layer.o')
    run.programs(builds)
    sys.exit(run.finish())


if __name__ == '__main__':
    main()
