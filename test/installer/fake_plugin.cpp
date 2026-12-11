// Stand-in for a NexaPOS plugin DLL in the installer update test
// (.github/workflows/installer-test.yml). The stand-in program imports it, so
// like the real plugins it is loaded - and locked - the moment the program starts.
extern "C" __declspec(dllexport) int FakePluginVersion() { return FAKE_VERSION; }
