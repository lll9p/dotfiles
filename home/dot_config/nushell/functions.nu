# Initialize keychain for SSH key management
# https://www.nushell.sh/cookbook/ssh_agent.html#keychain
def --env setup-keychain [] {
    if (which keychain | is-empty) {
        print "Keychain not found, it's over."
        return 1
    }

    let keychain_result = (do -i { ^keychain --eval --agents ssh id_ed25519 | complete })
    if $keychain_result.exit_code != 0 {
        print $"Failed to initialize keychain; exit code: ($keychain_result.exit_code)"
        return $keychain_result.exit_code
    }

    $keychain_result.stdout
    | lines
    | where {|it| not ($it | is-empty)}
    | parse "{k}={v}; export {k2};"
    | select k v
    | transpose --header-row
    | into record
    | load-env
}

def current-tty [] {
    if (which tty | is-empty) {
        return null
    }

    let tty_result = (do -i { ^tty | complete })
    if $tty_result.exit_code != 0 {
        return null
    }

    let tty_name = ($tty_result.stdout | str trim)
    if ($tty_name | is-empty) {
        return null
    }

    $tty_name
}

def --env refresh-gpg-tty [] {
    let tty_name = (current-tty)
    if $tty_name != null {
        $env.GPG_TTY = $tty_name
    }
}

def sync-gpg-agent-startup-tty [] {
    if (which gpg-connect-agent | is-empty) {
        return
    }

    do -i { ^gpg-connect-agent updatestartuptty /bye } | ignore
}

def --env setup-gpg [] {
    let os = $nu.os-info.name

    # Windows OpenSSH uses gpg-agent's named pipe; SSH_AUTH_SOCK points at a regular file and breaks it.
    if $os != "windows" and ('SSH_AUTH_SOCK' not-in $env) {
        $env.SSH_AUTH_SOCK = (do -i { ^gpgconf --list-dirs agent-ssh-socket | complete | get stdout | str trim })
    }

    if $os == "linux" {
        refresh-gpg-tty

        if ('TMUX' not-in $env) {
            sync-gpg-agent-startup-tty
        }
    } else if $os == "windows" {
        # Optimization: ps on Windows is slow. Just try to launch checking is internal.
        do -i { ^gpgconf --launch gpg-agent } | ignore
    }
}

# Add a note to a file
def note [...args] {
    let note_text = ($args | str join " ")
    let date = (date now | format date "%Y-%m-%d %H:%M:%S")
    print $"date: ($date)\n($note_text)\n" | save --append $"($nu.home-dir)/drafts.txt"
}

# Make a directory if it doesn't exist and cd into it
def mkcd [dirname: string] {
    if ($dirname | path exists) {
        print $"Directory ($dirname) already exists!"
        cd $dirname
    } else {
        mkdir $dirname
        cd $dirname
    }
}

# Diff with bat
def batdiff [] {
    git diff --name-only --relative --diff-filter=d
    | lines
    | each { |it| bat --diff $it }
}

def reset_mouse [] {
  let esc = (char -i 27)

  # close xterm/VT mouse tracking mode
  # 1000: normal tracking
  # 1002: button-event tracking
  # 1003: any-event tracking
  # 1006: SGR extended mouse mode
  print -n $"($esc)[?1000l($esc)[?1002l($esc)[?1003l($esc)[?1006l"

  # reset tty to sane
  ^stty sane | ignore
}

# Check if a Rust command exists, and install it if it doesn't
def check_cargo_commands [] {
    if (which cargo | is-empty) {
        print "Cargo not found! Please install Rust first with `curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh`"
        return 1
    }

    let commands = [
        { name: "fmt",     install: ["rustup", "component", "add", "rustfmt"]                },
        { name: "clippy",  install: ["rustup", "component", "add", "clippy"]                 },
        { name: "audit",   install: ["cargo",  "install",   "cargo-audit", "--features=fix"] },
        { name: "nextest", install: ["cargo",  "install",   "cargo-nextest"]                 },
        { name: "upgrade", install: ["cargo",  "install",   "cargo-edit"]                    },
    ]

    for cmd in $commands {
        let version_result = (do -i { ^cargo $cmd.name --version | complete })
        if $version_result.exit_code != 0 {
            print $"Installing cargo-($cmd.name)..."
            run-external $cmd.install
        }
    }
}

# update all installed packages
export def 'uv updateall' [] {
  # some packages should not be update
  let locks = [
              nvidia
              sympy
            ]
  let outdated = uv pip list --outdated --format=json
                   | from json | get name
                   | where {|o| not ($locks | any {|lock| ($o =~ $lock) })  }
  for $o in $outdated {
    uv pip install -U $o
  }
  let check_result = (do -i { ^uv pip check | complete })
  let conflicts = $check_result.stderr
                  | lines
                  | find --regex "`.*`,"
                  | str replace --regex "^.*`(.*)`,.*$" "$1"
  for $c in $conflicts {
    uv pip install $c
  }
}



# $env.VIRTUAL_ENVS:
# <list>:
#  <record>:
#   dir: path # venv directory
#   old_PATH  # <-> $env.PATH
#   old_PYTHONHOME  # <-> $env.PYTHONHOME
#   old_PYTHONPATH: <list<str>> # <-> $env.PYTHONPATH


# deactivate the newest venv
export def --env deactivate [] {
 # TODO: use return or something instead of default if nu ever adds it..

 let venv = ( # the venv you want to deactivate
  $env | get --optional VIRTUAL_ENVS | default []
  | reverse | get --optional 0 | default {}
 )

 load-env {
  VIRTUAL_ENVS: ( # remove it from the list
   $env | get --optional VIRTUAL_ENVS | default []
   | drop 1
  )

  # reset env vars
  PATH: ($venv | get --optional old_PATH | default $env.PATH)
  PYTHONHOME: ($venv | get --optional old_PYTHONHOME | default ($env | get --optional PYTHONHOME))
 }
}

# list the active venvs
export def list-env [] {
  ls ($env | get --optional VIRTUAL_ENVS) | get name
}

# register a venv
export def --env activate [
 dir: path = ''  # the venv directory (contains bin/ and pyvenv.cfg) (default: autodetect)
] {
 let dir = (
  if $dir == '' {
   let cfg = (ls */pyvenv.cfg | get -o 0)
   if ($cfg | is-empty) {
    error make { msg: "No pyvenv.cfg found in subdirectories" }
   }
   $cfg.name | path dirname
  } else {$dir}
  )
  let dir = ($dir | path expand)
  let bin_dir = (if $nu.os-info.name == "windows" { $dir | path join "Scripts" } else { $dir | path join "bin" })
  let expanded_bin_dir = ($bin_dir | path expand --no-symlink)

  if $nu.os-info.name == "windows" {
    let python_exe = ($bin_dir | path join "python.exe")
    let python3_exe = ($bin_dir | path join "python3.exe")

    if ($python_exe | path exists) and (not ($python3_exe | path exists)) {
      let _link_result = (do -i { ^powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -Command '& { New-Item -ItemType HardLink -Path $args[0] -Target $args[1] | Out-Null }' $python3_exe $python_exe | complete })
    }
  }

  load-env {
   VIRTUAL_ENVS: (
    $env | get --optional VIRTUAL_ENVS | default []
   | append {
    dir: $dir
    old_PATH: $env.PATH
    old_PYTHONHOME: ($env | get --optional PYTHONHOME)
    old_PYTHONPATH: ($env | get --optional PYTHONPATH)
   }
   )
   PATH: (
    $env.PATH
    | where {|path| ($path | path expand --no-symlink) != $expanded_bin_dir }
    | prepend $bin_dir
   )
  VIRTUAL_ENV: $dir  # for other scripts, etc
  PYTHONHOME: null
  PYTHONPATH: ([
   (if ($'($env.PWD)/tests' | path exists) { $'($env.PWD)/tests' }),
   (if ($'($env.PWD)/src' | path exists) { $'($env.PWD)/src' }),
  ] | flatten | compact)
 }
}
# change scoop-cn proxy url
def scoop-cn [url: string] {
    let url = $url | str replace --regex "/$" ""
    let buckets_dir = ($nu.home-dir | path join "scoop" "buckets")

    if not ($buckets_dir | path exists) {
        error make { msg: $"Scoop buckets directory not found: ($buckets_dir)" }
    }

    scoop config scoop_repo $"($url)/https://github.com/ScoopInstaller/Scoop"

    let main_bucket = ($buckets_dir | path join "main")
    if ($main_bucket | path exists) {
        git -C $main_bucket remote set-url origin $"($url)/https://github.com/ScoopInstaller/Main"
    }

    let cn_bucket = ($buckets_dir | path join "scoop-cn")
    if ($cn_bucket | path exists) {
        git -C $cn_bucket remote set-url origin $"($url)/https://github.com/duzyn/scoop-cn"
    }
}

def --env proxies [] {
  $env.http_proxy = "localhost:1081"
  $env.https_proxy = "localhost:1081"
  $env.socks_proxy = "localhost:1081"
}

def --env un-proxies [] {
  $env.http_proxy = ""
  $env.https_proxy = ""
  $env.socks_proxy = ""
}

def "with-proxies" [block: closure] {
    let proxy_env = {
        HTTP_PROXY: "http://127.0.0.1:1081"
        HTTPS_PROXY: "http://127.0.0.1:1081"
        ALL_PROXY: "socks5://127.0.0.1:1081"
        GRPC_ENABLE_HTTP_PROXY: 1
    }
    with-env $proxy_env {
        do $block
    }
}

def --env setup-pyvenv [] {
  $env.VIRTUAL_ENVS = "/usr/local/share/virtualenvs"
}

def --env setup-locale [] {
  if (($env | get --optional FROM | is-not-empty ) and ($env.FROM == "windows")) {
      $env.LANG = "zh_CN.UTF-8"
      $env.LC_ALL = "zh_CN.UTF-8"
  } else {
      $env.LANG = "en_US.UTF-8"
      $env.LC_ALL = "en_US.UTF-8"
  }
}

def --env startup [] {
    setup-locale
    setup-gpg
    if ($nu.os-info.name == "linux") {
      setup-pyvenv
      activate /usr/local/share/virtualenvs/common
    } else if ($nu.os-info.name == "windows") {
      # Activate work venv on Windows
      let work_venv = ($env.LOCALAPPDATA | path join "Programs" "virtualenvs" "work")
      if ($work_venv | path exists) {
        activate $work_venv
      }
    }
}
