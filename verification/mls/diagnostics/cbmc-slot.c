// Isolate a CBMC 6.11.0 index discrepancy without Rust or the media code.
// Native execution checks both indices. Under CBMC all three reads should agree.
#include <assert.h>

struct slot {
    unsigned char prefix;
    unsigned char bytes[2];
};

static void check(unsigned i) {
    struct slot slots[2] = {0};
    slots[i].bytes[0] = 17;
    const unsigned char *selected = slots[i].bytes;
    assert(slots[i].bytes[0] == 17);
    for (unsigned pos = 0; pos < 2; ++pos) {
        if (pos == i) {
            const unsigned char *observed = slots[pos].bytes;
            assert(observed[0] == 17);
        }
    }
    assert(selected[0] == 17);
}

#ifdef __CPROVER__
extern unsigned nondet_uint(void);
#endif

int main(void) {
#ifdef __CPROVER__
    check(nondet_uint() % 2);
#else
    check(0);
    check(1);
#endif
    return 0;
}
