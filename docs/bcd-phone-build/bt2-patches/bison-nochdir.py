# bison 3.8.2 on iOS: posix_spawn_file_actions_addchdir_np is marked unavailable, so the file does not compile.
# bison never asks for a directory change when it starts m4, so answer "not supported" instead.
# Usage: python3 -I bison-nochdir.py <bison src dir>
import sys

p = sys.argv[1] + "/lib/spawn_faction_addchdir.c"
s = open(p).read()
old = "  return posix_spawn_file_actions_addchdir_np (file_actions, path);\n"
if "bt2: no addchdir" not in s:
    if s.count(old) != 1:
        sys.exit("bison-nochdir: addchdir_np call not found")
    s = s.replace(old, "  return ENOSYS; /* bt2: no addchdir on iOS */\n")
    open(p, "w").write(s)
print("bison-nochdir: applied")
