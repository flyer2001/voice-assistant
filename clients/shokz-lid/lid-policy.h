#ifndef SHOKZ_LID_POLICY_H
#define SHOKZ_LID_POLICY_H

#include <stdbool.h>

typedef enum { LidUnknown, LidOpen, LidClosed } LidState;
typedef enum { WaitForOpen, ReadyForClose, DisconnectWhileClosed } LidPolicy;

static inline LidPolicy nextPolicy(LidPolicy previous, LidState lid, bool noExternalDisplay) {
    if (lid == LidOpen) {
        return ReadyForClose;
    }
    if (lid == LidClosed && noExternalDisplay && previous != WaitForOpen) {
        return DisconnectWhileClosed;
    }
    return WaitForOpen;
}

#endif
