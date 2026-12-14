# Make flex 2.6.4 work without fork(). Usage: python3 -I flex-nofork.py <flex src dir> <flex-nofork.c>
import sys

src, extra = sys.argv[1], sys.argv[2]

p = src + "/filter.c"
s = open(p).read()
if "filter_nofork_finish" not in s:
    old = "bool filter_apply_chain (struct filter * chain)\n{"
    if s.count(old) != 1:
        sys.exit("flex-nofork: filter_apply_chain not found in filter.c")
    s = s.replace(old, "static bool filter_apply_chain_fork (struct filter * chain)\n{")
    s = s.replace("\t\tfilter_apply_chain (chain->next);\n\telse\n\t\treturn true;",
                  "\t\tfilter_apply_chain_fork (chain->next);\n\telse\n\t\treturn true;")
    s += open(extra).read()
    open(p, "w").write(s)

p = src + "/main.c"
s = open(p).read()
if "filter_nofork_finish" not in s:
    old = "\texit_status = setjmp (flex_main_jmp_buf);\n\tif (exit_status){\n"
    if s.count(old) != 1:
        sys.exit("flex-nofork: setjmp block not found in main.c")
    s = s.replace(old, old + "\t\t{ extern int filter_nofork_finish (int); exit_status = filter_nofork_finish (exit_status); }\n")
    old = 'prev_stdout = freopen (outfilename, "w+", stdout);'
    if s.count(old) != 1:
        sys.exit("flex-nofork: freopen not found in main.c")
    s = s.replace(old, "{ extern FILE *nf_reopen (const char *); prev_stdout = nf_reopen (outfilename); }")
    open(p, "w").write(s)
print("flex-nofork: applied")
