/*
 * Minimal static PID 1 for Stage 1. Proves the kernel reached userspace,
 * prints the facts later stages depend on, then powers the VM off so
 * headless tests (and CI) terminate on their own.
 */
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include <sys/mount.h>
#include <sys/reboot.h>
#include <sys/utsname.h>

static void cat(const char *path)
{
	char buf[512];
	size_t n;
	FILE *f = fopen(path, "r");

	printf("--- %s\n", path);
	if (!f) {
		perror(path);
		return;
	}
	while ((n = fread(buf, 1, sizeof(buf), f)) > 0)
		fwrite(buf, 1, n, stdout);
	fclose(f);
}

/* Print only the /proc/filesystems lines Stage 2/3 rely on. */
static void check_fs(void)
{
	const char *want[] = { "squashfs", "overlay", "ext4", "vfat" };
	char line[128];
	FILE *f = fopen("/proc/filesystems", "r");

	if (!f)
		return;
	for (size_t i = 0; i < sizeof(want) / sizeof(want[0]); i++) {
		int found = 0;

		rewind(f);
		while (fgets(line, sizeof(line), f))
			if (strstr(line, want[i]))
				found = 1;
		printf("fs %-9s %s\n", want[i], found ? "OK" : "MISSING");
	}
	fclose(f);
}

int main(void)
{
	struct utsname u;

	mount("proc", "/proc", "proc", 0, NULL);
	mount("sysfs", "/sys", "sysfs", 0, NULL);
	mount("devtmpfs", "/dev", "devtmpfs", 0, NULL);

	uname(&u);
	printf("\n=== STAGE1 USERSPACE OK: %s %s %s ===\n", u.sysname, u.release, u.machine);
	cat("/proc/cmdline");
	cat("/proc/mtd");   /* pflash banks visible to Linux -> fw_printenv later */
	check_fs();
	printf("=== STAGE1 POWEROFF ===\n");
	fflush(stdout);

	sync();
	reboot(RB_POWER_OFF);   /* PSCI SYSTEM_OFF -> QEMU exits */
	for (;;)
		pause();
}
