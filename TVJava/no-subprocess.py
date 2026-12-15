"""Disable subprocess creation in the pinned tvOS-only OpenJDK checkout."""
from pathlib import Path

def disable(path, signature):
    source = Path(path)
    text = source.read_text()
    assert text.count(signature) == 1
    start = text.index(signature) + len(signature)
    end = text.index("\n}", start)
    source.write_text(text[:start] + "\n    errno = ENOSYS;\n    return -1;" + text[end:])

process = "src/java.base/unix/native/libjava/ProcessImpl_md.c"
disable(process, "\nforkChild(ChildStuff *c) {")
disable(process, "spawnChild(JNIEnv *env, jobject process, ChildStuff *c, const char *helperpath) {")
disable("src/hotspot/os/posix/os_posix.cpp", "int os::fork_and_exec(const char* cmd) {")

# The unused Unix child helper and launcher still compile into static archives.
import re
for path,count in [('libjava/childproc.c',4), ('libjli/java_md.c',3)]:
    source = Path('src/java.base/unix/native') / path
    text,n = re.subn(r'(?m)^( +)execv[ep]?\(.*\);$', r'\1errno = ENOSYS;', source.read_text())
    assert n == count, (path,n)
    source.write_text(text)

# Keep the OS-provided exception handling. tvOS has no API for replacing it.
source = Path("src/hotspot/os/posix/signals_posix.cpp")
key = "#if defined(__APPLE__)\n  // lldb (gdb)"
assert source.read_text().count(key) == 1
source.write_text(source.read_text().replace(key, "#if defined(__APPLE__) && !defined(__IOS__)\n  // lldb (gdb)"))

# Zero interprets bytecode. Its metadata cache only needs data pages.
source = Path("src/hotspot/os/bsd/os_bsd.cpp")
key = "bool os::pd_commit_memory(char* addr, size_t size, bool exec) {"
assert source.read_text().count(key) == 1
source.write_text(source.read_text().replace(key, key + """
#ifdef ZERO
  exec = false;  // Never request executable writable memory on tvOS.
#endif"""))

# Use the mobile port's late-loaded framework symbol lookup on tvOS as well.
for path in ("hotspot/os/posix/os_posix.cpp", "hotspot/share/prims/nativeLookup.cpp",
             "java.base/unix/native/libjava/jni_util_md.c"):
    source = Path("src") / path
    key = "defined(__ENVIRONMENT_IPHONE_OS_VERSION_MIN_REQUIRED__)"
    assert source.read_text().count(key) == 1
    source.write_text(source.read_text().replace(key, "defined(__IOS__)"))
