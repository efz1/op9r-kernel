#!/usr/bin/env python3
"""patch_kallsyms_hide.py -- make the SUSFS symbol hiding generic instead of list-based.

The 4.19 SUSFS backport hides KernelSU/SUSFS symbols from kallsyms by comparing against
a fixed list of 570 names. Anything KernelSU adds later (new BakaSU versions) leaks
through that list. This adds a token-based rule next to the list:

    hide a symbol if ksu / ksud / kernelsu / bakasu / susfs appears as a stand-alone
    name token, i.e. delimited by non-alphanumerics:  ksu_handle_initrc, __ksu_is_allow_uid,
    foo.ksu_sid, __initcall_kernelsu_init6, setup_ksu_cred_selinux

"checksum", "cksum", "chksum" never match (no token boundary), so networking and f2fs
symbols stay visible. KernelSU itself only resolves kernel symbols through kallsyms at
run time (never its own), so hiding its own symbols is safe.

usage: patch_kallsyms_hide.py <path/to/scripts/kallsyms.c>
"""
import sys

HELPER = r'''
/* op9r-build: generic companion to the fixed list below. Hide every symbol in which
 * ksu / ksud / kernelsu / bakasu / susfs appears as a stand-alone name token, so that
 * KernelSU-side symbols added after the list was generated cannot leak through it.
 * "checksum", "cksum", "chksum" do not match: there is no token boundary there.
 */
#include <ctype.h>
#include <strings.h>
static int ksu_root_token_symbol(const char *name)
{
	static const char * const tokens[] = { "ksu", "ksud", "kernelsu", "bakasu", "susfs" };
	const char *p = name;

	while (*p) {
		const char *start = p;
		size_t len;
		unsigned int i;

		if (!isalnum((unsigned char)*p)) {
			p++;
			continue;
		}
		while (isalnum((unsigned char)*p))
			p++;
		len = (size_t)(p - start);
		for (i = 0; i < ARRAY_SIZE(tokens); i++)
			if (strlen(tokens[i]) == len && !strncasecmp(start, tokens[i], len))
				return 1;
	}
	return 0;
}
'''

USE_OLD = "\t\tfor (p = ksu_susfs_prefixes; *p; p++)\n\t\t\tif (!strcmp(sym_name, *p))\n\t\t\t\treturn 0;\n"
USE_NEW = USE_OLD + "\t\tif (ksu_root_token_symbol(sym_name))\n\t\t\treturn 0;\n"


def main():
    path = sys.argv[1]
    s = open(path).read()
    if "ksu_root_token_symbol" in s:
        print("kallsyms.c: generic hide rule already present")
        return
    anchor = "static int ksu_susfs_symbol_hide;\n"
    assert s.count(anchor) == 1, "kallsyms.c: flag anchor not found"
    assert s.count(USE_OLD) == 1, "kallsyms.c: list lookup anchor not found"
    s = s.replace(anchor, anchor + HELPER)
    s = s.replace(USE_OLD, USE_NEW)
    open(path, "w").write(s)
    print("kallsyms.c: generic hide rule added")


if __name__ == "__main__":
    main()
