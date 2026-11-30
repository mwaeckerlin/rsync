/**

init: minimal, shell-free entrypoint of mwaeckerlin/rsync.

The runtime image contains no shell, no perl, no busybox — only rsync, its
shared libraries and this program.

Behaviour:

  1. Without RSYNCD_MODULES, one synchronisation: rsync with RSYNC_OPTIONS
     (default "-avP --delete", separated by white space) followed by the
     arguments of the container.
  2. With RSYNCD_MODULES, the rsync daemon: every entry, separated by white
     space, is name=path (read only, as in rsync), name=path:ro or
     name=path:rw. All entries are checked first, then written to
     /run/rsyncd/rsyncd.conf and printed to the log; rsync then runs
     --daemon --no-detach on port 8873 with that configuration, followed by
     the arguments of the container.

A name holds letters, digits, '.', '_' and '-', a path starts with '/' and
holds the same characters and '/', so no value can add a parameter or a
module of its own to the configuration.

  3. For the daemon of RSYNCD_MODULES, optionally:
     - RSYNCD_AUTH_USERS, user names separated by white space: every module
       asks for a user and a password (auth users);
     - RSYNCD_SECRETS_FILE, the file with one name:password line per user,
       such as a docker secret: it is checked and copied to
       /run/rsyncd/rsyncd.secrets with mode 0600, as rsync demands it, and
       neither the file nor a password is printed;
     - RSYNCD_HOSTS_ALLOW, addresses, networks or host names separated by
       white space: every other client is refused (hosts allow).
     Each of them without RSYNCD_MODULES, users without the file, the file
     without users, and a user without a password stop the start.

*/

#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

#include <cctype>
#include <cstdio>
#include <cstdlib>
#include <fstream>
#include <iostream>
#include <map>
#include <set>
#include <sstream>
#include <stdexcept>
#include <string>
#include <vector>

namespace {

constexpr const char *RSYNC        = "/usr/bin/rsync";
constexpr const char *CONF_PATH    = "/run/rsyncd/rsyncd.conf";
constexpr const char *SECRETS_PATH = "/run/rsyncd/rsyncd.secrets";
constexpr const char *NAME_CHARS   = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-";
constexpr const char *PATH_CHARS   = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-/";
constexpr const char *HOST_CHARS   = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-:/*?";

std::string
env_or(const char *name, const std::string &fallback = {}) {
  const char *v = std::getenv(name);
  return (v && *v) ? std::string(v) : fallback;
}

std::vector<std::string>
words(const std::string &text) {
  std::istringstream in(text);
  std::vector<std::string> result;
  for (std::string word; in >> word;) result.push_back(word);
  return result;
}

bool
only(const std::string &value, const char *allowed) {
  return !value.empty() && value.find_first_not_of(allowed) == std::string::npos;
}

struct Module {
  std::string name, path;
  bool writable;
};

std::runtime_error
invalid(const std::string &entry, const std::string &why) {
  return std::runtime_error("invalid RSYNCD_MODULES entry '" + entry + "': " + why);
}

Module
module(const std::string &entry) {
  const auto equals = entry.find('=');
  if (equals == std::string::npos) throw invalid(entry, "write name=path, name=path:ro or name=path:rw");
  Module m{entry.substr(0, equals), entry.substr(equals + 1), false};
  const std::string mode = m.path.size() > 3 ? m.path.substr(m.path.size() - 3) : std::string();
  if (mode == ":rw" || mode == ":ro") {
    m.writable = mode == ":rw";
    m.path.resize(m.path.size() - 3);
  }
  if (!only(m.name, NAME_CHARS)) throw invalid(entry, "a name holds letters, digits, '.', '_' and '-' only");
  std::string lower;
  for (unsigned char c : m.name) lower += static_cast<char>(std::tolower(c));
  if (lower == "global") throw invalid(entry, "'global' is the section of the global parameters of rsync");
  if (!only(m.path, PATH_CHARS) || m.path[0] != '/')
    throw invalid(entry, "a path starts with '/' and holds letters, digits, '/', '.', '_' and '-' only");
  return m;
}

std::runtime_error
invalid(const std::string &variable, const std::string &entry, const std::string &why) {
  return std::runtime_error("invalid " + variable + " entry '" + entry + "': " + why);
}

std::string
join(const std::vector<std::string> &items, const std::string &separator) {
  std::string out;
  for (const auto &item : items) out += (out.empty() ? "" : separator) + item;
  return out;
}

// the user names of RSYNCD_AUTH_USERS
std::vector<std::string>
auth_users(const std::string &value) {
  std::vector<std::string> users;
  std::set<std::string> seen;
  for (const auto &user : words(value)) {
    if (!only(user, NAME_CHARS))
      throw invalid("RSYNCD_AUTH_USERS", user, "a user name holds letters, digits, '.', '_' and '-' only");
    if (!seen.insert(user).second) throw invalid("RSYNCD_AUTH_USERS", user, "the user is given twice");
    users.push_back(user);
  }
  return users;
}

// the clients of RSYNCD_HOSTS_ALLOW
std::vector<std::string>
hosts_allow(const std::string &value) {
  std::vector<std::string> hosts;
  for (const auto &host : words(value)) {
    if (!only(host, HOST_CHARS))
      throw invalid("RSYNCD_HOSTS_ALLOW", host,
                    "an entry is an address, a network address/mask or a host name, with letters, digits, "
                    "'.', '_', '-', ':', '/', '*' and '?' only");
    hosts.push_back(host);
  }
  return hosts;
}

// the checked name:password lines of the secrets file; the names go to users
std::string
secrets(const std::string &path, std::set<std::string> &users) {
  if (!only(path, PATH_CHARS) || path[0] != '/')
    throw std::runtime_error("invalid RSYNCD_SECRETS_FILE '" + path +
                             "': a path starts with '/' and holds letters, digits, '/', '.', '_' and '-' only");
  std::ifstream in(path, std::ios::binary);
  if (!in) throw std::runtime_error("cannot read RSYNCD_SECRETS_FILE " + path);
  std::string content, line;
  for (std::size_t number = 1; std::getline(in, line); ++number) {
    if (!line.empty() && line.back() == '\r') line.pop_back();
    if (line.empty()) continue;
    const auto colon = line.find(':');
    const std::string name = colon == std::string::npos ? std::string() : line.substr(0, colon);
    if (colon == std::string::npos || !only(name, NAME_CHARS) || colon + 1 == line.size())
      throw std::runtime_error("invalid line " + std::to_string(number) + " of RSYNCD_SECRETS_FILE " + path +
                               ": write name:password, the name with letters, digits, '.', '_' and '-'");
    if (!users.insert(name).second)
      throw std::runtime_error("the user " + name + " is given twice in RSYNCD_SECRETS_FILE " + path);
    content += line + "\n";
  }
  if (users.empty()) throw std::runtime_error("RSYNCD_SECRETS_FILE " + path + " holds no name:password line");
  return content;
}

// a file only the running user can read, as rsync demands it of a secrets file
void
write_private(const char *path, const std::string &content) {
  const int fd = ::open(path, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW, 0600);
  if (fd < 0) throw std::runtime_error(std::string("cannot write ") + path);
  if (::fchmod(fd, 0600) != 0) {
    ::close(fd);
    throw std::runtime_error(std::string("cannot set the mode 0600 of ") + path);
  }
  std::size_t done = 0;
  while (done < content.size()) {
    const ssize_t n = ::write(fd, content.data() + done, content.size() - done);
    if (n <= 0) {
      ::close(fd);
      throw std::runtime_error(std::string("cannot write ") + path);
    }
    done += static_cast<std::size_t>(n);
  }
  if (::close(fd) != 0) throw std::runtime_error(std::string("cannot write ") + path);
}

} // namespace

int main(int argc, char *argv[]) try {
  std::vector<std::string> command{RSYNC};
  const auto entries = words(env_or("RSYNCD_MODULES"));
  const std::string secrets_path = env_or("RSYNCD_SECRETS_FILE");
  if (entries.empty()) {
    for (const char *name : {"RSYNCD_AUTH_USERS", "RSYNCD_SECRETS_FILE", "RSYNCD_HOSTS_ALLOW"})
      if (!env_or(name).empty())
        throw std::runtime_error(std::string(name) + " applies to the daemon of RSYNCD_MODULES only, which is not set");
    for (const auto &option : words(env_or("RSYNC_OPTIONS", "-avP --delete"))) command.push_back(option);
  } else {
    const auto users = auth_users(env_or("RSYNCD_AUTH_USERS"));
    const auto hosts = hosts_allow(env_or("RSYNCD_HOSTS_ALLOW"));
    std::string conf = "log file = /dev/stdout\nuse chroot = no\n";
    std::string secret_lines;
    if (!users.empty() || !secrets_path.empty()) {
      if (users.empty())
        throw std::runtime_error("RSYNCD_SECRETS_FILE is used only with RSYNCD_AUTH_USERS, which is not set");
      if (secrets_path.empty())
        throw std::runtime_error("RSYNCD_AUTH_USERS needs RSYNCD_SECRETS_FILE, the file with the passwords");
      std::set<std::string> known;
      secret_lines = secrets(secrets_path, known);
      for (const auto &user : users)
        if (!known.count(user))
          throw std::runtime_error("the user " + user + " of RSYNCD_AUTH_USERS has no password in RSYNCD_SECRETS_FILE " +
                                   secrets_path);
      conf += "auth users = " + join(users, ", ") + "\nsecrets file = " + SECRETS_PATH + "\n";
    }
    if (!hosts.empty()) conf += "hosts allow = " + join(hosts, " ") + "\n";
    std::set<std::string> names;
    for (const auto &entry : entries) {
      const Module m = module(entry);
      if (!names.insert(m.name).second) throw invalid(entry, "the module " + m.name + " is given twice");
      conf += "\n[" + m.name + "]\npath = " + m.path + "\nread only = " + (m.writable ? "no" : "yes") + "\n";
    }
    if (!secret_lines.empty()) write_private(SECRETS_PATH, secret_lines);
    std::ofstream out(CONF_PATH, std::ios::binary | std::ios::trunc);
    out << conf;
    out.close();
    if (!out) throw std::runtime_error(std::string("cannot write the daemon configuration ") + CONF_PATH);
    std::cerr << "**** " << CONF_PATH << ":\n" << conf << std::flush;
    command.insert(command.end(), {"--daemon", "--no-detach", "--port=8873", std::string("--config=") + CONF_PATH});
  }
  command.insert(command.end(), argv + 1, argv + argc);

  std::vector<char *> exec_argv;
  for (auto &arg : command) exec_argv.push_back(arg.data());
  exec_argv.push_back(nullptr);
  execv(RSYNC, exec_argv.data());
  std::perror(RSYNC);
  return 1;
} catch (const std::exception &e) {
  std::cerr << "**** ERROR: " << e.what() << std::endl;
  return 1;
} catch (...) {
  std::cerr << "**** UNKNOWN ERROR" << std::endl;
  return 1;
}
