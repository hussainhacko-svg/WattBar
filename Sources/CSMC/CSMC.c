#include "CSMC.h"

_Static_assert(sizeof(SMCKeyData_t) == 80, "SMCKeyData_t must be exactly 80 bytes");
_Static_assert(offsetof(SMCKeyData_t, key) == 0, "key offset mismatch");
_Static_assert(offsetof(SMCKeyData_t, vers) == 4, "vers offset mismatch");
_Static_assert(offsetof(SMCKeyData_t, pLimitData) == 12, "pLimitData offset mismatch");
_Static_assert(offsetof(SMCKeyData_t, keyInfo) == 28, "keyInfo offset mismatch");
_Static_assert(offsetof(SMCKeyData_t, result) == 40, "result offset mismatch");
_Static_assert(offsetof(SMCKeyData_t, status) == 41, "status offset mismatch");
_Static_assert(offsetof(SMCKeyData_t, data8) == 42, "data8 offset mismatch");
_Static_assert(offsetof(SMCKeyData_t, data32) == 44, "data32 offset mismatch");
_Static_assert(offsetof(SMCKeyData_t, bytes) == 48, "bytes offset mismatch");
