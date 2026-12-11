#ifndef RUNNER_UPDATE_GUARD_H_
#define RUNNER_UPDATE_GUARD_H_

#include <windows.h>

// Held by NexaPOS Setup (windows/setup/NexaPOS.iss) while it replaces the
// program files. On 2026-12-11 NexaPOS was opened again two seconds into an
// update: that copy locked the files Setup had not reached yet, the silent
// update stopped half way and the till kept the old screens while reporting
// the new version. A NexaPOS started during an update therefore quits at once;
// Setup opens it itself when the files are in place.
constexpr wchar_t kUpdateInProgressName[] =
    L"Local\\com.nexapos.NexaPOS.update-in-progress";

// True while Setup holds [name]. Setup runs as administrator, so an ordinary
// NexaPOS may be refused access to the signal ("access denied") - it still
// exists, so that counts as an update in progress too.
inline bool UpdateInProgress(const wchar_t* name) {
  ::SetLastError(ERROR_SUCCESS);
  HANDLE signal = ::OpenMutexW(SYNCHRONIZE, FALSE, name);
  if (signal != nullptr) {
    ::CloseHandle(signal);
    return true;
  }
  return ::GetLastError() == ERROR_ACCESS_DENIED;
}

#endif  // RUNNER_UPDATE_GUARD_H_
