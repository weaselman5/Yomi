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
