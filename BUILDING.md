# Building Lurker

## Flatpak

```sh
flatpak install --user flathub org.flatpak.Builder
flatpak run org.flatpak.Builder --user --install-deps-from=flathub --install \
    --force-clean build/flatpak packaging/flatpak/io.github.sp1r17.Lurker.yml
flatpak run io.github.sp1r17.Lurker
```

The first build compiles Odin, mpv and their dependencies, and takes a while.

## Linux

To build and install without Flatpak, you need:

- [mpv](https://mpv.io) (libmpv), SDL3, SDL3_image, libcurl, fontconfig and Wayland
- [streamlink](https://streamlink.github.io)
- [Odin](https://odin-lang.org), a recent build, to compile

On Fedora:

```sh
sudo dnf install mpv-libs SDL3 SDL3_image libcurl fontconfig libwayland-client streamlink
```

For Japanese, Chinese and Korean text, install Noto Sans CJK
(`google-noto-sans-cjk-fonts` on Fedora, `noto-fonts-cjk` on Arch,
`fonts-noto-cjk` on Debian and Ubuntu).

Then:

```sh
./install.sh
```

This builds a release and installs it to `~/.local`, with an entry and icon in
the application menu. Use `--prefix <dir>` to install elsewhere, or `--uninstall`
to remove it.

To build without installing, run `./build.sh release`. The binary is written to
`build/lurker`.

## Windows

Run `packaging\windows\build.ps1` from an "x64 Native Tools" prompt with Odin on
the PATH. It downloads libmpv and streamlink, and makes the installer if Inno
Setup is installed.

## macOS

Install Odin and Homebrew, then:

```sh
brew install sdl3 sdl3_image mpv curl dylibbundler
packaging/macos/build.sh
```

This makes `build/macos/Lurker.app`, with mpv and streamlink inside, and a disk
image holding it. The app needs the macOS version it was built on, or later.

## Tests

```sh
./build.sh test
```
