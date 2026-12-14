//@ runDefault("--useDollarVM=1", "--useConcurrentJIT=false", "--useFTLJIT=false")
// A put_by_id transition that grows the out-of-line storage and that only the LLInt has run must reach the DFG as
// "no information", as it does over the asm LLInt (whose slow path does not cache such a transition), even though the
// Swift LLInt's slow path caches it for its own fast path. The DFG then ends the path with a ForceOSRExit at that store
// instead of compiling the transition, so $vm.dfgTrue() after the stores never runs in DFG code.

let takeStores = true;

function make() { return { }; }
noInline(make);

function test(v) {
    let o = make();
    if (takeStores) {
        // A literal { } holds 6 inline properties: the 7th store grows the out-of-line storage.
        o.a = v; o.b = v; o.c = v; o.d = v; o.e = v; o.f = v; o.g = v; o.h = v; o.i = v; o.j = v;
        if (o.j !== v)
            throw new Error("bad store");
        return $vm.dfgTrue();
    }
    return o;
}
noInline(test);

// Profile the stores in the LLInt only: the baseline compile comes after the branch stops being taken.
for (let i = 0; i < 10; i++)
    test(i);
takeStores = false;
for (let i = 0; i < 100000; i++)
    test(i);

takeStores = true;
let ranInDFG = 0;
for (let i = 0; i < 10; i++) {
    if (test(i) === true)
        ranInDFG++;
}
if (ranInDFG)
    throw new Error("the DFG compiled a grow transition that only the LLInt had profiled (" + ranInDFG + " of 10 calls)");
