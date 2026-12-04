// webspace-confine: runs a program under Landlock and a seccomp filter
// (PLATFORM-015). The AppImage runs WebKit's web processes through it where
// bubblewrap cannot start (linux/wpe_root.patch), and the app runs the
// built-in tor and its pluggable transports through it everywhere
// (TOR-029); the snap runs each web process through it too, where strict
// confinement leaves WebKit no bubblewrap. Needs no privilege, no user
// namespace and no library beyond libc.
//
//   webspace-confine [--profile web-process] [--read P] [--exec P]
//                    [--write P] [--device P] [--no-tcp] -- PROGRAM [ARG...]
//   webspace-confine --probe
//
// What every profile may read is the system's: /usr, /etc, the library
// directories, /proc and /sys, never a home directory. --read, --exec and
// --write add places; a path that does not exist is skipped. A kernel
// without Landlock gets the seccomp filter alone, and the line on standard
// error says so. --probe prints the Landlock ABI this kernel offers, 0 for
// none.

#include <errno.h>
#include <fcntl.h>
#include <linux/audit.h>
#include <linux/filter.h>
#include <linux/seccomp.h>
#include <sched.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/prctl.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <unistd.h>

#include <dirent.h>
#include <string>
#include <vector>

#if __BYTE_ORDER__ != __ORDER_LITTLE_ENDIAN__
#error "the seccomp filter reads the low word of an argument at its offset"
#endif

#if defined(__x86_64__)
#define WS_AUDIT_ARCH AUDIT_ARCH_X86_64
#elif defined(__aarch64__)
#define WS_AUDIT_ARCH AUDIT_ARCH_AARCH64
#else
#error "webspace-confine knows the system calls of x86_64 and aarch64 only"
#endif

// The Landlock ABI, stable since Linux 5.13, declared here because the
// build host's headers (Ubuntu 22.04's) predate most of it.
#ifndef __NR_landlock_create_ruleset
#define __NR_landlock_create_ruleset 444
#define __NR_landlock_add_rule 445
#define __NR_landlock_restrict_self 446
#endif

namespace {

constexpr uint64_t kExecute = 1ULL << 0;
constexpr uint64_t kWriteFile = 1ULL << 1;
constexpr uint64_t kReadFile = 1ULL << 2;
constexpr uint64_t kReadDir = 1ULL << 3;
constexpr uint64_t kRemoveDir = 1ULL << 4;
constexpr uint64_t kRemoveFile = 1ULL << 5;
constexpr uint64_t kMakeChar = 1ULL << 6;
constexpr uint64_t kMakeDir = 1ULL << 7;
constexpr uint64_t kMakeReg = 1ULL << 8;
constexpr uint64_t kMakeSock = 1ULL << 9;
constexpr uint64_t kMakeFifo = 1ULL << 10;
constexpr uint64_t kMakeBlock = 1ULL << 11;
constexpr uint64_t kMakeSym = 1ULL << 12;
constexpr uint64_t kRefer = 1ULL << 13;     // ABI 2
constexpr uint64_t kTruncate = 1ULL << 14;  // ABI 3
constexpr uint64_t kIoctlDev = 1ULL << 15;  // ABI 5

constexpr uint64_t kNetBindTcp = 1ULL << 0;     // ABI 4
constexpr uint64_t kNetConnectTcp = 1ULL << 1;  // ABI 4

constexpr uint64_t kScopeAbstractUnix = 1ULL << 0;  // ABI 6
constexpr uint64_t kScopeSignal = 1ULL << 1;        // ABI 6

constexpr uint32_t kCreateRulesetVersion = 1U << 0;
constexpr int kRulePathBeneath = 1;

struct RulesetAttr {
  uint64_t handled_access_fs;
  uint64_t handled_access_net;
  uint64_t scoped;
};

struct __attribute__((packed)) PathBeneath {
  uint64_t allowed_access;
  int32_t parent_fd;
};

// What a right may be granted on a file that is not a directory.
constexpr uint64_t kFileRights = kExecute | kWriteFile | kReadFile | kTruncate | kIoctlDev;

constexpr uint64_t kRead = kReadFile | kReadDir;
constexpr uint64_t kExec = kRead | kExecute;
constexpr uint64_t kWrite = kRead | kWriteFile | kRemoveDir | kRemoveFile | kMakeDir |
                            kMakeReg | kMakeSock | kMakeFifo | kMakeSym | kRefer | kTruncate;
constexpr uint64_t kDevice = kReadFile | kWriteFile | kIoctlDev;

enum class Profile { none, webProcess };

struct Place {
  std::string path;
  uint64_t access;
};

struct Policy {
  std::vector<Place> places;
  bool noTcp = false;
  bool abstractUnix = true;
};

int landlockAbi() {
  long abi = syscall(__NR_landlock_create_ruleset, nullptr, 0, kCreateRulesetVersion);
  return abi < 0 ? 0 : static_cast<int>(abi);
}

uint64_t handledFs(int abi) {
  uint64_t fs = kExecute | kWriteFile | kReadFile | kReadDir | kRemoveDir | kRemoveFile |
                kMakeChar | kMakeDir | kMakeReg | kMakeSock | kMakeFifo | kMakeBlock | kMakeSym;
  if (abi >= 2) fs |= kRefer;
  if (abi >= 3) fs |= kTruncate;
  if (abi >= 5) fs |= kIoctlDev;
  return fs;
}

const char* env(const char* name) {
  const char* v = getenv(name);
  return v && *v ? v : nullptr;
}

std::string home() {
  const char* h = env("HOME");
  return h ? h : "";
}

std::string xdg(const char* var, const char* fallback) {
  if (const char* v = env(var)) return v;
  std::string h = home();
  return h.empty() ? "" : h + "/" + fallback;
}

void add(Policy& p, const std::string& path, uint64_t access) {
  if (!path.empty() && path[0] == '/') p.places.push_back({path, access});
}

void addPathList(Policy& p, const char* var, uint64_t access) {
  const char* v = env(var);
  if (!v) return;
  std::string list = v;
  size_t start = 0;
  while (start <= list.size()) {
    size_t end = list.find(':', start);
    if (end == std::string::npos) end = list.size();
    add(p, list.substr(start, end - start), access);
    start = end + 1;
  }
}

std::string parentOf(const std::string& path) {
  size_t slash = path.rfind('/');
  return slash == std::string::npos || slash == 0 ? "" : path.substr(0, slash);
}

// What any program needs to start and run: the system's files, never a
// user's.
void addSystem(Policy& p) {
  for (const char* dir : {"/usr", "/lib", "/lib32", "/lib64", "/libx32", "/bin", "/sbin",
                          "/nix/store", "/run/current-system"})
    add(p, dir, kExec);
  // A snap's own files, where the snap runs it.
  if (const char* snap = env("SNAP")) add(p, snap, kExec);
  for (const char* dir : {"/etc", "/proc", "/sys", "/var/cache/fontconfig"}) add(p, dir, kRead);
  for (const char* dev : {"/dev/null", "/dev/zero", "/dev/full", "/dev/random", "/dev/urandom"})
    add(p, dev, kDevice);
}

// The places WebKit's bubblewrap launcher binds into a web process's
// sandbox (BubblewrapLauncher.cpp), so the two confinements give a page
// the same files: the bundle, fonts, GStreamer's plugins and registry, the
// sound server's configuration and the GPU, sound and video devices. No
// TCP, as bubblewrap gives it no network.
void addWebProcess(Policy& p) {
  add(p, env("WEBSPACE_WPE_ROOT") ? env("WEBSPACE_WPE_ROOT") : "", kExec);
  std::string h = home();
  std::string config = xdg("XDG_CONFIG_HOME", ".config");
  std::string data = xdg("XDG_DATA_HOME", ".local/share");
  std::string cache = xdg("XDG_CACHE_HOME", ".cache");

  add(p, config + "/fontconfig", kRead);
  add(p, h + "/.fontconfig", kRead);
  add(p, h + "/.fonts.conf", kRead);
  add(p, config + "/.fonts.conf.d", kRead);
  add(p, data + "/fonts", kRead);
  add(p, h + "/.fonts", kRead);
  add(p, cache + "/fontconfig", kWrite);
  const char* dataDirs = env("XDG_DATA_DIRS");
  std::string dirs = dataDirs ? dataDirs : "/usr/local/share:/usr/share";
  for (size_t s = 0; s <= dirs.size();) {
    size_t e = dirs.find(':', s);
    if (e == std::string::npos) e = dirs.size();
    std::string d = dirs.substr(s, e - s);
    if (!d.empty()) add(p, d + "/fonts", kRead);
    s = e + 1;
  }
  // The machine's fonts, where a snap's desktop interface shows them.
  add(p, "/var/lib/snapd/hostfs/usr/share/fonts", kRead);
  add(p, "/var/lib/snapd/hostfs/usr/local/share/fonts", kRead);

  for (const char* var : {"GST_PLUGIN_PATH_1_0", "GST_PLUGIN_PATH", "GST_PLUGIN_SYSTEM_PATH_1_0",
                          "GST_PLUGIN_SYSTEM_PATH", "GST_PRESET_PATH"})
    addPathList(p, var, kExec);
  const char* registry = env("GST_REGISTRY_1_0") ? env("GST_REGISTRY_1_0") : env("GST_REGISTRY");
  add(p, registry ? parentOf(registry) : cache + "/gstreamer-1.0", kWrite);

  add(p, config + "/pulse", kRead);
  add(p, h + "/.pulse", kRead);
  add(p, h + "/.asoundrc", kRead);
  add(p, "/dev/snd", kDevice | kReadDir);
  add(p, "/dev/shm", kWrite);
  for (const char* dev : {"/dev/dri", "/dev/udmabuf", "/dev/mali", "/dev/mali0", "/dev/umplock",
                          "/dev/nvidiactl", "/dev/nvidia-modeset", "/dev/nvidia-uvm",
                          "/dev/nvidia-uvm-tools"})
    add(p, dev, kDevice | kReadDir);
  if (DIR* d = opendir("/dev")) {
    while (dirent* e = readdir(d)) {
      if (!strncmp(e->d_name, "video", 5) || !strncmp(e->d_name, "nvidia", 6))
        add(p, std::string("/dev/") + e->d_name, kDevice);
    }
    closedir(d);
  }

  // WebKit gives a web process the network when the remote inspector is on.
  p.noTcp = !env("WEBKIT_INSPECTOR_SERVER") && !env("WEBKIT_INSPECTOR_HTTP_SERVER");
}

// Applies [policy] to this process and what it runs. Returns the ABI it
// applied, 0 where the kernel has no Landlock.
int restrict(const Policy& policy) {
  int abi = landlockAbi();
  if (abi < 1) return 0;
  RulesetAttr attr = {};
  attr.handled_access_fs = handledFs(abi);
  size_t size = sizeof(uint64_t);
  if (abi >= 4) {
    size = 2 * sizeof(uint64_t);
    if (policy.noTcp) attr.handled_access_net = kNetBindTcp | kNetConnectTcp;
  }
  if (abi >= 6) {
    size = sizeof(RulesetAttr);
    attr.scoped = kScopeSignal | (policy.abstractUnix ? kScopeAbstractUnix : 0);
  }
  int ruleset = static_cast<int>(syscall(__NR_landlock_create_ruleset, &attr, size, 0));
  if (ruleset < 0) {
    fprintf(stderr, "webspace-confine: landlock_create_ruleset: %s\n", strerror(errno));
    exit(126);
  }
  for (const Place& place : policy.places) {
    int fd = open(place.path.c_str(), O_PATH | O_CLOEXEC);
    if (fd < 0) continue;
    struct stat st;
    if (fstat(fd, &st) != 0) {
      close(fd);
      continue;
    }
    uint64_t allowed = place.access & attr.handled_access_fs;
    if (!S_ISDIR(st.st_mode)) allowed &= kFileRights;
    PathBeneath rule = {allowed, fd};
    if (allowed && syscall(__NR_landlock_add_rule, ruleset, kRulePathBeneath, &rule, 0) != 0) {
      fprintf(stderr, "webspace-confine: landlock_add_rule %s: %s\n", place.path.c_str(),
              strerror(errno));
      exit(126);
    }
    close(fd);
  }
  if (syscall(__NR_landlock_restrict_self, ruleset, 0) != 0) {
    fprintf(stderr, "webspace-confine: landlock_restrict_self: %s\n", strerror(errno));
    exit(126);
  }
  close(ruleset);
  return abi;
}

// The system calls WebKit's bubblewrap launcher refuses a web process
// (setupSeccomp in BubblewrapLauncher.cpp), with io_uring, bpf and
// userfaultfd beside them: none is something a page's process or tor needs.
void filter() {
  std::vector<sock_filter> f;
  auto stmt = [&](uint16_t code, uint32_t k) { f.push_back(BPF_STMT(code, k)); };
  auto jump = [&](uint16_t code, uint32_t k, uint8_t jt, uint8_t jf) {
    f.push_back(BPF_JUMP(code, k, jt, jf));
  };
  const uint32_t kill = SECCOMP_RET_KILL_PROCESS;
  const uint32_t allow = SECCOMP_RET_ALLOW;
  auto errnoOf = [](int e) { return SECCOMP_RET_ERRNO | (static_cast<uint32_t>(e) & SECCOMP_RET_DATA); };

  stmt(BPF_LD | BPF_W | BPF_ABS, offsetof(seccomp_data, arch));
  jump(BPF_JMP | BPF_JEQ | BPF_K, WS_AUDIT_ARCH, 1, 0);
  stmt(BPF_RET | BPF_K, kill);
  stmt(BPF_LD | BPF_W | BPF_ABS, offsetof(seccomp_data, nr));
#if defined(__x86_64__)
  // x32's numbers reach the same calls under other numbers.
  jump(BPF_JMP | BPF_JGE | BPF_K, 0x40000000, 0, 1);
  stmt(BPF_RET | BPF_K, kill);
#endif

  struct Refused {
    long nr;
    int err;
  };
  const Refused refused[] = {
    {__NR_syslog, EPERM},
#ifdef __NR_uselib
    {__NR_uselib, EPERM},
#endif
    {__NR_acct, EPERM},
#ifdef __NR_modify_ldt
    {__NR_modify_ldt, EPERM},
#endif
    {__NR_quotactl, EPERM},
    {__NR_add_key, EPERM},
    {__NR_keyctl, EPERM},
    {__NR_request_key, EPERM},
    {__NR_move_pages, EPERM},
    {__NR_mbind, EPERM},
    {__NR_get_mempolicy, EPERM},
    {__NR_set_mempolicy, EPERM},
    {__NR_migrate_pages, EPERM},
    {__NR_unshare, EPERM},
    {__NR_setns, EPERM},
    {__NR_mount, EPERM},
#ifdef __NR_umount
    {__NR_umount, EPERM},
#endif
    {__NR_umount2, EPERM},
    {__NR_pivot_root, EPERM},
    {__NR_chroot, EPERM},
    {__NR_clone3, ENOSYS},
    {__NR_open_tree, ENOSYS},
    {__NR_move_mount, ENOSYS},
    {__NR_fsopen, ENOSYS},
    {__NR_fsconfig, ENOSYS},
    {__NR_fsmount, ENOSYS},
    {__NR_fspick, ENOSYS},
    {__NR_mount_setattr, ENOSYS},
    {__NR_perf_event_open, EPERM},
    {__NR_personality, EPERM},
    {__NR_ptrace, EPERM},
    {__NR_process_vm_readv, EPERM},
    {__NR_process_vm_writev, EPERM},
    {__NR_bpf, EPERM},
    {__NR_userfaultfd, EPERM},
    {__NR_io_uring_setup, ENOSYS},
    {__NR_io_uring_enter, ENOSYS},
    {__NR_io_uring_register, ENOSYS},
  };
  for (const Refused& r : refused) {
    jump(BPF_JMP | BPF_JEQ | BPF_K, static_cast<uint32_t>(r.nr), 0, 1);
    stmt(BPF_RET | BPF_K, errnoOf(r.err));
  }

  // clone may make a thread or a process, never a namespace.
  const uint32_t namespaces = CLONE_NEWNS | CLONE_NEWCGROUP | CLONE_NEWUTS | CLONE_NEWIPC |
                              CLONE_NEWUSER | CLONE_NEWPID | CLONE_NEWNET;
  jump(BPF_JMP | BPF_JEQ | BPF_K, __NR_clone, 0, 5);
  stmt(BPF_LD | BPF_W | BPF_ABS, offsetof(seccomp_data, args[0]));
  stmt(BPF_ALU | BPF_AND | BPF_K, namespaces);
  jump(BPF_JMP | BPF_JEQ | BPF_K, 0, 0, 1);
  stmt(BPF_RET | BPF_K, allow);
  stmt(BPF_RET | BPF_K, errnoOf(EPERM));

  // No typing into the terminal the app was started from.
  jump(BPF_JMP | BPF_JEQ | BPF_K, __NR_ioctl, 0, 5);
  stmt(BPF_LD | BPF_W | BPF_ABS, offsetof(seccomp_data, args[1]));
  jump(BPF_JMP | BPF_JEQ | BPF_K, TIOCSTI, 2, 0);
  jump(BPF_JMP | BPF_JEQ | BPF_K, TIOCLINUX, 1, 0);
  stmt(BPF_RET | BPF_K, allow);
  stmt(BPF_RET | BPF_K, errnoOf(EPERM));

  stmt(BPF_RET | BPF_K, allow);

  sock_fprog prog = {static_cast<unsigned short>(f.size()), f.data()};
  if (prctl(PR_SET_SECCOMP, SECCOMP_MODE_FILTER, &prog) != 0) {
    fprintf(stderr, "webspace-confine: seccomp: %s\n", strerror(errno));
    exit(126);
  }
}

int usage() {
  fprintf(stderr,
          "usage: webspace-confine [--profile web-process] [--read P] [--exec P] [--write P]\n"
          "                        [--device P] [--no-tcp] -- PROGRAM [ARG...]\n"
          "       webspace-confine --probe\n");
  return 2;
}

}  // namespace

int main(int argc, char** argv) {
  if (argc == 2 && !strcmp(argv[1], "--probe")) {
    printf("%d\n", landlockAbi());
    return 0;
  }
  Policy policy;
  Profile profile = Profile::none;
  int i = 1;
  for (; i < argc; i++) {
    std::string a = argv[i];
    if (a == "--") {
      i++;
      break;
    }
    bool hasValue = i + 1 < argc;
    if (a == "--profile" && hasValue) {
      std::string name = argv[++i];
      if (name != "web-process") return usage();
      profile = Profile::webProcess;
    } else if (a == "--read" && hasValue) {
      add(policy, argv[++i], kRead);
    } else if (a == "--exec" && hasValue) {
      add(policy, argv[++i], kExec);
    } else if (a == "--write" && hasValue) {
      add(policy, argv[++i], kWrite);
    } else if (a == "--device" && hasValue) {
      add(policy, argv[++i], kDevice);
    } else if (a == "--no-tcp") {
      policy.noTcp = true;
    } else {
      return usage();
    }
  }
  if (i >= argc) return usage();

  addSystem(policy);
  switch (profile) {
    case Profile::webProcess:
      addWebProcess(policy);
      break;
    case Profile::none:
      break;
  }

  if (prctl(PR_SET_NO_NEW_PRIVS, 1, 0, 0, 0) != 0) {
    fprintf(stderr, "webspace-confine: no_new_privs: %s\n", strerror(errno));
    return 126;
  }
  int abi = restrict(policy);
  filter();
  if (abi > 0)
    fprintf(stderr, "webspace-confine: %s confined: landlock ABI %d, seccomp\n", argv[i], abi);
  else
    fprintf(stderr, "webspace-confine: %s confined: seccomp only, this kernel has no Landlock\n",
            argv[i]);
  execvp(argv[i], argv + i);
  fprintf(stderr, "webspace-confine: %s: %s\n", argv[i], strerror(errno));
  return 127;
}
