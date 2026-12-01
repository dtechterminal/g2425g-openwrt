/* soak SECONDS: one nice-19 spinner pinned per CPU; prints loop counts per CPU
 * (millions) over the interval. Compare idle vs under load to get CPU headroom. */
#define _GNU_SOURCE
#include <sched.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>
#include <signal.h>
#include <sys/mman.h>
#include <sys/resource.h>
#include <sys/wait.h>
#include <time.h>
static volatile unsigned long *cnt;
int main(int argc, char **argv) {
	int secs = argc > 1 ? atoi(argv[1]) : 10, n = sysconf(_SC_NPROCESSORS_ONLN), i;
	pid_t pid[16];
	cnt = mmap(0, 4096, PROT_READ|PROT_WRITE, MAP_SHARED|MAP_ANONYMOUS, -1, 0);
	for (i = 0; i < n && i < 16; i++) {
		if (!(pid[i] = fork())) {
			cpu_set_t s; CPU_ZERO(&s); CPU_SET(i, &s);
			sched_setaffinity(0, sizeof(s), &s);
			setpriority(PRIO_PROCESS, 0, 19);
			volatile unsigned long *c = &cnt[i * 8];
			for (;;) (*c)++;
		}
	}
	sleep(1);
	unsigned long a[16], b[16];
	for (i = 0; i < n; i++) a[i] = cnt[i * 8];
	sleep(secs);
	for (i = 0; i < n; i++) b[i] = cnt[i * 8];
	for (i = 0; i < n; i++) { kill(pid[i], SIGKILL); waitpid(pid[i], 0, 0); }
	for (i = 0; i < n; i++) printf("%lu ", (b[i] - a[i]) / 100000 / secs);
	printf("\n");
	return 0;
}
