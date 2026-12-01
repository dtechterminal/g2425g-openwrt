/* rpchost <ubus socket> <plugin.so>: a minimal rpcd plugin host. It connects to a
 * PRIVATE ubusd, dlopen()s one rpcd plugin (e.g. /usr/lib/rpcd/luci.so) and calls its
 * init(), so the plugin's ubus object (luci-rpc) lives on that private bus only. It
 * never touches rpcd's UCI savedirs or sessions (unlike starting a second rpcd), and
 * the plugin's own calls to other ubus objects (dhcp leases, network.rrdns) find
 * nothing on the private bus and complete without them. */
#include <dlfcn.h>
#include <stdio.h>
#include <libubox/uloop.h>
#include <libubus.h>
#include <rpcd/plugin.h>

static bool acc(const char *a, const char *b, const char *c, const char *d) { return true; }
static void scb(struct rpc_session_cb *cb) { }

int main(int argc, char **argv)
{
	static struct rpc_daemon_ops ops = { .session_access = acc,
		.session_create_cb = scb, .session_destroy_cb = scb };
	struct ubus_context *ctx;
	struct rpc_plugin *p;
	void *h;

	if (argc < 3) return 2;
	uloop_init();
	if (!(ctx = ubus_connect(argv[1]))) { fprintf(stderr, "ubus connect\n"); return 1; }
	ubus_add_uloop(ctx);
	if (!(h = dlopen(argv[2], RTLD_NOW | RTLD_LOCAL))) { fprintf(stderr, "%s\n", dlerror()); return 1; }
	if (!(p = dlsym(h, "rpc_plugin")) || p->init(&ops, ctx)) { fprintf(stderr, "init\n"); return 1; }
	fprintf(stderr, "rpchost ready\n");
	uloop_run();
	return 0;
}
