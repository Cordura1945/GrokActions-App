
/* ---- no-fork filter chain (added by bt2.sh: fork() does not work on this device) ----
 * flex's output goes to a temporary file. When flex ends, each filter is run in turn,
 * file to file: the header/C preambles, m4 (started with posix_spawn), the #line fixer.
 */
#include <spawn.h>
#include <fcntl.h>
#include <sys/wait.h>
#include <errno.h>
extern char **environ;

static struct filter *nf_chain = NULL;
static int nf_out = -1;          /* where the finished C file goes */
static char nf_base[900];

static void nf_name (char *buf, size_t n, int k)
{
	snprintf (buf, n, "%s.nf%d", nf_base, k);
}

/* freopen() on stdout does not redirect on this device; open + dup2 does. */
FILE *nf_reopen (const char *path)
{
	int     fd;

	fflush (stdout);
	if ((fd = open (path, O_RDWR | O_CREAT | O_TRUNC, 0666)) < 0)
		return NULL;
	if (dup2 (fd, fileno (stdout)) == -1) {
		close (fd);
		return NULL;
	}
	close (fd);
	clearerr (stdout);
	return stdout;
}

bool filter_apply_chain (struct filter *chain)
{
	char    raw[1024];

	if (!chain)
		return true;
	fflush (stdout);
	fflush (stderr);
	if (outfilename)
		snprintf (nf_base, sizeof nf_base, "%s", outfilename);
	else {
		const char *t = getenv ("TMPDIR");
		snprintf (nf_base, sizeof nf_base, "%s/flex%ld", t && *t ? t : ".", (long) getpid ());
	}
	if ((nf_out = dup (fileno (stdout))) == -1)
		flexfatal (_("dup(1) failed"));
	nf_name (raw, sizeof raw, 0);
	if (nf_reopen (raw) == NULL)
		lerr (_("could not create %s"), raw);
	nf_chain = chain;
	return true;
}

static int nf_copy (FILE *in, FILE *out)
{
	char    buf[4096];
	size_t  k;

	while ((k = fread (buf, 1, sizeof buf, in)) > 0)
		if (fwrite (buf, 1, k, out) != k)
			return -1;
	return ferror (in) ? -1 : 0;
}

static int nf_tee (const char *inname, const char *outname, int header)
{
	FILE   *in = fopen (inname, "r"), *o = fopen (outname, "w");
	int     r;

	if (!in || !o) {
		if (in) fclose (in);
		if (o) fclose (o);
		return -1;
	}
	fputs (check_4_gnu_m4, o);
	fputs ("m4_changecom`'m4_dnl\n", o);
	fputs ("m4_changequote`'m4_dnl\n", o);
	fputs ("m4_changequote([[,]])[[]]m4_dnl\n", o);
	fputs ("m4_define([[M4_YY_NOOP]])[[]]m4_dnl\n", o);
	if (header) {
		fputs ("m4_define( [[M4_YY_IN_HEADER]],[[]])m4_dnl\n", o);
		fprintf (o, "#ifndef %sHEADER_H\n", prefix);
		fprintf (o, "#define %sHEADER_H 1\n", prefix);
		fprintf (o, "#define %sIN_HEADER 1\n\n", prefix);
		fprintf (o, "m4_define( [[M4_YY_OUTFILE_NAME]],[[%s]])m4_dnl\n",
			 headerfilename ? headerfilename : "<stdout>");
	}
	else
		fprintf (o, "m4_define( [[M4_YY_OUTFILE_NAME]],[[%s]])m4_dnl\n",
			 outfilename ? outfilename : "<stdout>");
	r = nf_copy (in, o);
	if (header) {
		fprintf (o, "\n");
		if (gen_line_dirs)
			fprintf (o, "#line 4000 \"M4_YY_OUTFILE_NAME\"\n");
		fprintf (o, "#undef %sIN_HEADER\n", prefix);
		fprintf (o, "#endif /* %sHEADER_H */\n", prefix);
		fputs ("m4_undefine( [[M4_YY_IN_HEADER]])m4_dnl\n", o);
	}
	fclose (in);
	if (ferror (o))
		r = -1;
	if (fclose (o))
		r = -1;
	return r;
}

static int nf_ext (struct filter *f, const char *inname, const char *outname)
{
	posix_spawn_file_actions_t fa;
	pid_t   pid;
	int     in, out, rc, st = 0;

	if ((in = open (inname, O_RDONLY)) < 0)
		return -1;
	if ((out = open (outname, O_WRONLY | O_CREAT | O_TRUNC, 0644)) < 0) {
		close (in);
		return -1;
	}
	posix_spawn_file_actions_init (&fa);
	posix_spawn_file_actions_adddup2 (&fa, in, 0);
	posix_spawn_file_actions_adddup2 (&fa, out, 1);
	posix_spawn_file_actions_addclose (&fa, in);
	posix_spawn_file_actions_addclose (&fa, out);
	rc = posix_spawnp (&pid, f->argv[0], &fa, NULL, (char *const *) f->argv, environ);
	posix_spawn_file_actions_destroy (&fa);
	close (in);
	close (out);
	if (rc) {
		fprintf (stderr, "%s: could not start %s: %s\n", program_name, f->argv[0], strerror (rc));
		return -1;
	}
	while (waitpid (pid, &st, 0) < 0)
		if (errno != EINTR)
			return -1;
	if (!WIFEXITED (st) || WEXITSTATUS (st) != 0) {
		fprintf (stderr, "%s: %s failed\n", program_name, f->argv[0]);
		return -1;
	}
	return 0;
}

static int nf_linedirs (const char *inname, const char *outname)
{
	FILE   *in = fopen (inname, "r"), *o = fopen (outname, "w");
	char   *buf;
	const size_t readsz = 512;
	int     lineno = 1, r = 0;
	bool    in_gen = true, last_was_blank = false;

	if (!in || !o) {
		if (in) fclose (in);
		if (o) fclose (o);
		return -1;
	}
	buf = malloc (readsz);
	if (!buf)
		flexerror (_("malloc failed in filter_fix_linedirs"));
	while (fgets (buf, (int) readsz, in)) {
		regmatch_t m[10];

		if (buf[0] == '#' && regexec (&regex_linedir, buf, 3, m, 0) == 0) {
			char   *fname = regmatch_dup (&m[2], buf);

			if (strcmp (fname, outfilename ? outfilename : "<stdout>") == 0
			    || strcmp (fname, headerfilename ? headerfilename : "<stdout>") == 0) {
				char   *s1 = fname, *s2;
				char    filename[MAXLINE];

				s2 = filename;
				while ((s2 - filename) < (MAXLINE - 1) && *s1) {
					if (*s1 == '\\')
						*s2++ = '\\';
					if (*s1 == '\"')
						*s2++ = '\\';
					*s2++ = *s1++;
				}
				*s2 = '\0';
				in_gen = true;
				snprintf (buf, readsz, "#line %d \"%s\"\n", lineno, filename);
			}
			else
				in_gen = false;
			free (fname);
			last_was_blank = false;
		}
		else if (in_gen && regexec (&regex_blank_line, buf, 0, NULL, 0) == 0) {
			if (last_was_blank)
				continue;
			last_was_blank = true;
		}
		else
			last_was_blank = false;
		fputs (buf, o);
		lineno++;
	}
	free (buf);
	fclose (in);
	if (ferror (o))
		r = -1;
	if (fclose (o))
		r = -1;
	return r;
}

/* Run the filters from f on, starting with the file numbered k. Returns the number of
 * the file holding the result, or -1. */
static int nf_run (struct filter *f, int k, int *next, int header)
{
	char    a[1024], b[1024];
	int     r;

	for (; f; f = f->next) {
		int     n = (*next)++;

		nf_name (a, sizeof a, k);
		nf_name (b, sizeof b, n);
		if (f->filter_func == filter_tee_header)
			r = nf_tee (a, b, header);
		else if (f->filter_func == filter_fix_linedirs)
			r = nf_linedirs (a, b);
		else if (f->filter_func)
			r = -1;
		else
			r = nf_ext (f, a, b);
		if (r)
			return -1;
		k = n;
	}
	return k;
}

/* Called once when flex ends. status is flex's exit status plus one; returns the same. */
int filter_nofork_finish (int status)
{
	struct filter *chain = nf_chain;
	char    a[1024];
	int     next = 1, k, i, bad = 0;

	if (!chain)
		return status;
	nf_chain = NULL;
	if (status == 1) {
		fflush (stdout);
		if (ferror (stdout))
			bad = 1;
		/* the C file */
		if (!bad && (k = nf_run (chain, 0, &next, 0)) >= 0) {
			FILE   *in, *o = fdopen (nf_out, "w");

			nf_name (a, sizeof a, k);
			in = fopen (a, "r");
			if (!in || !o || nf_copy (in, o) || fflush (o))
				bad = 1;
			if (in) fclose (in);
			if (o) fclose (o);
			nf_out = -1;
		}
		else
			bad = 1;
		/* the header file: the first filter makes its own start, the rest run again */
		if (!bad && chain->filter_func == filter_tee_header && chain->extra) {
			if ((k = nf_run (chain, 0, &next, 1)) >= 0) {
				FILE   *in, *o = fopen ((char *) chain->extra, "w");

				nf_name (a, sizeof a, k);
				in = fopen (a, "r");
				if (!in || !o || nf_copy (in, o) || fflush (o))
					bad = 1;
				if (in) fclose (in);
				if (o) fclose (o);
			}
			else
				bad = 1;
		}
		if (bad) {
			fprintf (stderr, "%s: error writing output file %s\n", program_name,
				 outfilename ? outfilename : "<stdout>");
			status = 2;
		}
	}
	else
		next = 64;
	if (nf_out >= 0)
		close (nf_out);
	for (i = 0; i < next; i++) {
		nf_name (a, sizeof a, i);
		unlink (a);
	}
	return status;
}
