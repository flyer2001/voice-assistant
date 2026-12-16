#include "lid-policy.h"
#include <assert.h>

int main(void) {
    assert(nextPolicy(WaitForOpen, LidClosed, true) == WaitForOpen);
    assert(nextPolicy(WaitForOpen, LidOpen, false) == ReadyForClose);
    assert(nextPolicy(ReadyForClose, LidClosed, false) == WaitForOpen);
    assert(nextPolicy(WaitForOpen, LidClosed, true) == WaitForOpen);
    assert(nextPolicy(ReadyForClose, LidClosed, true) == DisconnectWhileClosed);
    assert(nextPolicy(DisconnectWhileClosed, LidClosed, true) == DisconnectWhileClosed);
    assert(nextPolicy(DisconnectWhileClosed, LidClosed, false) == WaitForOpen);
    assert(nextPolicy(DisconnectWhileClosed, LidOpen, true) == ReadyForClose);
    assert(nextPolicy(DisconnectWhileClosed, LidUnknown, true) == WaitForOpen);
    return 0;
}
