/* cpurun <cmd> [args...]: run a command at nice 5 with stdout/stderr to /dev/null and
 * print its user+sys CPU time in ms (wait4() rusage, which includes the children the
 * command itself waited for), with microsecond resolution. Exit status of the command
 * is appended as " rc=N" when it is not 0. */
#include <fcntl.h>
#include <stdio.h>
#include <sys/resource.h>
#include <sys/wait.h>
#include <unistd.h>

int main(int argc, char **argv)
{
	struct rusage ru;
	int st;
	pid_t p = fork();
	if (p == 0) {
		int fd = open("/dev/null", O_WRONLY);
		dup2(fd, 1); dup2(fd, 2);
		setpriority(PRIO_PROCESS, 0, 5);
		execvp(argv[1], argv + 1);
		_exit(127);
	}
	wait4(p, &st, 0, &ru);
	printf("%.1f", (ru.ru_utime.tv_sec + ru.ru_stime.tv_sec) * 1e3 + (ru.ru_utime.tv_usec + ru.ru_stime.tv_usec) / 1e3);
	if (!WIFEXITED(st) || WEXITSTATUS(st)) printf(" rc=%d", WIFEXITED(st) ? WEXITSTATUS(st) : 128 + WTERMSIG(st));
	printf("\n");
	return 0;
}
