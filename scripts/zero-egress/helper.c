// scripts/zero-egress.sh helper, compiled on demand with clang into a temporary folder.
//   helper spawn <program> [args…]   starts the program as a process of its own; prints "spawned <pid>" to stderr.
//   helper check <pid>…              prints "<pid> sandboxed=<0|1>" using sandbox_check(2).
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>
extern int responsibility_spawnattrs_setdisclaim(posix_spawnattr_t *attrs, int disclaim);
extern int sandbox_check(pid_t pid, const char *operation, int type, ...);
extern char **environ;

int main(int argc, char **argv) {
  if (argc >= 3 && strcmp(argv[1], "spawn") == 0) {
    posix_spawnattr_t a; posix_spawnattr_init(&a); responsibility_spawnattrs_setdisclaim(&a, 1);
    pid_t pid; int r = posix_spawn(&pid, argv[2], NULL, &a, argv + 2, environ);
    if (r) { perror("posix_spawn"); return 127; }
    fprintf(stderr, "spawned %d\n", pid); fflush(stderr);
    int st; waitpid(pid, &st, 0); return WIFEXITED(st) ? WEXITSTATUS(st) : 128;
  }
  if (argc >= 3 && strcmp(argv[1], "check") == 0) {
    for (int i = 2; i < argc; i++) { pid_t p = atoi(argv[i]); printf("%d sandboxed=%d\n", p, sandbox_check(p, NULL, 0) == 1); }
    return 0;
  }
  fprintf(stderr, "usage: helper spawn <program> [args…] | helper check <pid>…\n"); return 64;
}
