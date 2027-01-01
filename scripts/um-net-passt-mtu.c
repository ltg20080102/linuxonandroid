// SPDX-License-Identifier: GPL-2.0-or-later
/*
 * passt-mtu1500 -- start the companion passt with a link-compatible MTU.
 *
 * umnet hands passt an inherited AF_UNIX stream socket instead of a tap.  In
 * that mode passt derives the MTU it advertises over DHCP/NDP from the L2
 * maximum frame size, which for a socket link is IP_MAX_MTU, so the guest is
 * offered 65520.  Armbian's dhcpcd honours DHCP option 26 and installs a
 * route MTU of 65520 on a vec0 whose real MTU is 1500.  TCP then stalls after
 * the first small response: on the phone this was reproducible as
 * "1076 out of 6365 bytes received" from an HTTP server, and writing
 * "ip route replace default ... mtu 1500" made the same fetch complete.
 *
 * This launcher exists so the fix stays on the host side, at the exact place
 * where the socket-backed link is created.  It execs the sibling
 * "passt-bionic" (or $UM_PASST_BINARY) with the caller's arguments and adds
 * "-m 1500" (or $UM_PASST_MTU).  umnet only needs to be pointed at this
 * launcher instead of at passt directly:
 *
 *   umnet --passt ./passt-mtu1500_bionic ...
 *
 * Static bionic, like the other helpers: an Android app cannot exec a shell
 * script from an arbitrary directory and has no dynamic loader for glibc.
 *
 * The cleaner long-term fix is for umnet to pass "-m 1500" to passt itself;
 * this launcher lets the bridge and the release umnet binary stay unchanged
 * while the MTU contract is being settled.
 */
#include <errno.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

int main(int argc, char **argv)
{
	const char *real = getenv("UM_PASST_BINARY");
	const char *mtu = getenv("UM_PASST_MTU");
	char self[PATH_MAX];
	char sibling[PATH_MAX];
	char **nargv;
	ssize_t n;
	char *slash;
	int i;

	if (!real || !*real) {
		n = readlink("/proc/self/exe", self, sizeof(self) - 1);
		if (n <= 0) {
			perror("passt-mtu1500: readlink /proc/self/exe");
			return 127;
		}
		self[n] = '\0';
		slash = strrchr(self, '/');
		if (!slash) {
			fprintf(stderr, "passt-mtu1500: no directory in %s\n", self);
			return 127;
		}
		*slash = '\0';
		if (snprintf(sibling, sizeof(sibling), "%s/passt-bionic", self) >=
		    (int)sizeof(sibling)) {
			fprintf(stderr, "passt-mtu1500: path too long\n");
			return 127;
		}
		real = sibling;
	}

	if (!mtu || !*mtu)
		mtu = "1500";

	nargv = calloc((size_t)argc + 3, sizeof(*nargv));
	if (!nargv) {
		perror("passt-mtu1500: calloc");
		return 127;
	}
	nargv[0] = "passt";
	for (i = 1; i < argc; i++)
		nargv[i] = argv[i];
	nargv[argc] = "-m";
	nargv[argc + 1] = (char *)mtu;
	nargv[argc + 2] = NULL;

	execv(real, nargv);
	fprintf(stderr, "passt-mtu1500: exec %s: %s\n", real, strerror(errno));
	return 127;
}
