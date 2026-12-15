#!/usr/bin/env bash
# Interactive Arch Linux installer based on the user's arch guide.
# Run from the Arch ISO as root: bash arch-install.sh
set -Eeuo pipefail
IFS=$'\n\t'

SCRIPT_VERSION='1.2.3'
LOG_FILE="${LOG_FILE:-/tmp/arch-install-$(date +%Y%m%d-%H%M%S).log}"
exec > >(tee -a "$LOG_FILE") 2>&1

RED=$'\033[31m'; GREEN=$'\033[32m'; YELLOW=$'\033[33m'; RESET=$'\033[0m'
info() { printf '%s[INFO]%s %s\n' "$GREEN" "$RESET" "$*"; }
warn() { printf '%s[WARN]%s %s\n' "$YELLOW" "$RESET" "$*"; }
die() { printf '%s[ERROR]%s %s\n' "$RED" "$RESET" "$*" >&2; exit 1; }
confirm() {
  local answer
  read -r -p "$1 [y/N]: " answer
  [[ "$answer" =~ ^([yY]|[yY][eE][sS])$ ]]
}
require_root() { [[ $EUID -eq 0 ]] || die 'Run this script as root.'; }
require_cmd() { command -v "$1" >/dev/null 2>&1 || die "Required command not found: $1"; }

prompt_password_pair() {
  local label="$1" first second
  while true; do
    read -r -s -p "$label: " first
    printf '\n' >&2
    read -r -s -p "Confirm $label: " second
    printf '\n' >&2
    [[ -n "$first" ]] || { warn 'Password cannot be empty.'; continue; }
    [[ "$first" != *:* ]] || { warn 'Passwords cannot contain a colon.'; continue; }
    if [[ "$first" == "$second" ]]; then
      REPLY="$first"
      unset first second
      return 0
    fi
    warn 'Passwords do not match. Try again.'
    unset first second
  done
}

usage() {
  cat <<USAGE
Arch Guide Installer v${SCRIPT_VERSION}

Usage:
  bash arch-install.sh          Interactive installation from the Arch ISO
  bash arch-install.sh --post   Post-installation on the installed system (run as a regular user)
  bash arch-install.sh --help   Show this help

WARNING: Installation formats the selected Linux root partition and the selected /boot partition.
The existing ESP mounted at /efi will not be formatted. GRUB will be installed for UEFI.
USAGE
}

configure_fast_mirrors() {
  local country tmp_mirrorlist
  read -r -p 'Country for Reflector mirror selection [Russia]: ' country
  country=${country:-Russia}

  if ! command -v reflector >/dev/null 2>&1; then
    info 'Reflector is not installed. Installing it in the live environment...'
    pacman -Sy --needed --noconfirm reflector || {
      warn 'Could not install Reflector. The current mirror list will be used.'
      return 0
    }
  fi

  tmp_mirrorlist="$(mktemp /tmp/arch-mirrorlist.XXXXXX)"
  info "Finding fast HTTPS mirrors for country: $country ..."
  if reflector --country "$country" --protocol https --latest 20 \
      --sort rate --connection-timeout 5 --download-timeout 10 \
      --save "$tmp_mirrorlist" && grep -qE '^Server[[:space:]]*=' "$tmp_mirrorlist"; then
    cp "$tmp_mirrorlist" /etc/pacman.d/mirrorlist
    rm -f "$tmp_mirrorlist"
    info 'Mirror list updated. First selected mirrors:'
    grep -E '^Server[[:space:]]*=' /etc/pacman.d/mirrorlist | head -n 5
  else
    rm -f "$tmp_mirrorlist"
    warn 'Reflector could not find suitable mirrors; the original mirror list has been preserved.'
    confirm 'Continue with the current mirrors?' || die 'Aborting before partition formatting.'
  fi
}

select_disk() {
  echo 'Available disks:' >&2
  lsblk -dpno NAME,SIZE,MODEL,TYPE | awk '$4 == "disk"' >&2
  local disk
  read -r -p 'Disk containing the prepared partitions (e.g. /dev/nvme0n1): ' disk
  [[ -b "$disk" ]] || die "Not a block device: $disk"
  printf '%s' "$disk"
}

select_partition() {
  local prompt="$1" disk="$2" part
  echo "Partitions on disk $disk:" >&2
  lsblk -pno NAME,SIZE,FSTYPE,PARTTYPE,MOUNTPOINTS "$disk" >&2
  read -r -p "$prompt: " part
  [[ -b "$part" ]] || die "Partition not found: $part"
  [[ "$part" != "$disk" ]] || die 'Specify a partition, not the entire disk.'
  printf '%s' "$part"
}

install_live() {
  require_root
  for cmd in pacstrap arch-chroot genfstab lsblk blkid mkfs.fat mkfs.xfs; do require_cmd "$cmd"; done
  [[ -d /sys/firmware/efi ]] || die 'The live ISO was not booted in UEFI mode. Reboot the USB drive in UEFI mode.'

  echo '=== Arch Linux: Interactive Installer ==='
  warn 'This installer targets UEFI, XFS, GRUB, NVIDIA, and the partition layout described in your guide.'
  warn 'The installer does NOT create partitions. Prepare them in advance using cfdisk.'
  local disk root_part boot_part esp_part username hostname timezone root_uuid
  disk="$(select_disk)"
  root_part="$(select_partition 'Root partition for XFS (e.g. /dev/nvme0n1p6)' "$disk")"
  boot_part="$(select_partition '/boot partition (FAT32, e.g. /dev/nvme0n1p5)' "$disk")"
  esp_part="$(select_partition 'Existing EFI System Partition for /efi (e.g. /dev/nvme0n1p1)' "$disk")"

  [[ "$root_part" != "$boot_part" && "$root_part" != "$esp_part" && "$boot_part" != "$esp_part" ]] || die 'The same partition cannot be used for multiple mount points.'
  local disk_name root_parent boot_parent esp_parent esp_fs
  disk_name="$(basename "$disk")"
  root_parent="$(lsblk -no PKNAME "$root_part" | xargs)"
  boot_parent="$(lsblk -no PKNAME "$boot_part" | xargs)"
  esp_parent="$(lsblk -no PKNAME "$esp_part" | xargs)"
  [[ "$root_parent" == "$disk_name" && "$boot_parent" == "$disk_name" && "$esp_parent" == "$disk_name" ]] || die 'All three selected partitions must belong to the selected disk.'
  esp_fs="$(blkid -s TYPE -o value "$esp_part" 2>/dev/null || true)"
  [[ "$esp_fs" == 'vfat' ]] || die "The /efi partition must be an existing FAT-formatted ESP (detected: ${esp_fs:-unknown}). It will not be formatted."
  echo
  echo 'Selected layout:'
  printf '  Disk:        %s\n  /:          %s (will be formatted as XFS)\n  /boot:      %s (will be formatted as FAT32)\n  /efi:       %s (existing contents will be preserved)\n' "$disk" "$root_part" "$boot_part" "$esp_part"
  warn 'Make sure /efi is the existing Windows/UEFI ESP. Do not format it.'
  confirm 'Continue? This will erase all data on / and /boot' || die 'Cancelled by user.'

  read -r -p 'Username for the regular user account [user]: ' username
  username=${username:-user}
  [[ "$username" =~ ^[a-z_][a-z0-9_-]*\$?$ ]] || die 'Invalid username.'
  prompt_password_pair 'Regular user password'
  user_password="$REPLY"
  prompt_password_pair 'Root password'
  root_password="$REPLY"
  unset REPLY

  read -r -p 'Hostname [arch-pc]: ' hostname
  hostname=${hostname:-arch-pc}
  [[ "$hostname" =~ ^[a-zA-Z0-9][a-zA-Z0-9.-]*$ ]] || die 'Invalid hostname.'
  read -r -p 'Time zone [Europe/Moscow]: ' timezone
  timezone=${timezone:-Europe/Moscow}
  [[ -e "/usr/share/zoneinfo/$timezone" ]] || die "Unknown time zone: $timezone"

  # Select working mirrors before any destructive formatting and before pacstrap.
  configure_fast_mirrors

  info 'Formatting selected partitions...'
  mkfs.fat -F 32 "$boot_part"
  mkfs.xfs -f "$root_part"
  mount "$root_part" /mnt
  mkdir -p /mnt/boot /mnt/efi
  mount "$boot_part" /mnt/boot
  mount "$esp_part" /mnt/efi

  info 'Installing the base system...'
  pacstrap -K /mnt \
    base linux linux-firmware intel-ucode xfsprogs dosfstools zram-generator \
    nvidia-open nvidia-utils nvidia-settings networkmanager \
    pipewire pipewire-pulse wireplumber base-devel git nano sudo grub efibootmgr os-prober fuse3
  genfstab -U /mnt >> /mnt/etc/fstab

  root_uuid="$(blkid -s PARTUUID -o value "$root_part")"
  [[ -n "$root_uuid" ]] || die 'Could not determine the root partition PARTUUID.'
  export INSTALL_USERNAME="$username" INSTALL_HOSTNAME="$hostname" INSTALL_TIMEZONE="$timezone" INSTALL_ROOT_PARTUUID="$root_uuid"
  export INSTALL_BOOT_PART="$boot_part"

  info 'Configuring the system inside arch-chroot...'
  arch-chroot /mnt /usr/bin/env \
    INSTALL_USERNAME="$username" INSTALL_HOSTNAME="$hostname" INSTALL_TIMEZONE="$timezone" \
    INSTALL_ROOT_PARTUUID="$root_uuid" INSTALL_BOOT_PART="$boot_part" /bin/bash -s <<'CHROOT'
set -Eeuo pipefail
ln -sf "/usr/share/zoneinfo/$INSTALL_TIMEZONE" /etc/localtime
hwclock --systohc

sed -i '/^#\?en_US.UTF-8 UTF-8$/d; /^#\?ru_RU.UTF-8 UTF-8$/d' /etc/locale.gen
printf '%s\n' 'en_US.UTF-8 UTF-8' 'ru_RU.UTF-8 UTF-8' >> /etc/locale.gen
locale-gen
echo 'LANG=en_US.UTF-8' > /etc/locale.conf
echo "$INSTALL_HOSTNAME" > /etc/hostname

useradd -m -G wheel,video,audio -s /bin/bash "$INSTALL_USERNAME"
printf '\n%%wheel ALL=(ALL:ALL) ALL\n' > /etc/sudoers.d/10-wheel
chmod 0440 /etc/sudoers.d/10-wheel
visudo -cf /etc/sudoers

systemctl enable NetworkManager
cat > /etc/systemd/zram-generator.conf <<'ZRAM'
[zram0]
zram-size = 16G
compression-algorithm = zstd
swap-priority = 100
ZRAM

fallocate -l 32G /swapfile
chmod 600 /swapfile
mkswap /swapfile
printf '%s\n' '/swapfile none swap defaults,pri=10 0 0' >> /etc/fstab

# GRUB stores its EFI executable on the existing ESP (/efi) and its
# modules/configuration on the separate FAT32 /boot partition.
sed -i 's/^#\?GRUB_DISABLE_OS_PROBER=.*/GRUB_DISABLE_OS_PROBER=false/' /etc/default/grub
if ! grep -q '^GRUB_DISABLE_OS_PROBER=' /etc/default/grub; then
  printf '\nGRUB_DISABLE_OS_PROBER=false\n' >> /etc/default/grub
fi
sed -i 's/^GRUB_CMDLINE_LINUX_DEFAULT=.*/GRUB_CMDLINE_LINUX_DEFAULT="nvidia_drm.modeset=1 nvidia_drm.fbdev=1"/' /etc/default/grub

sed -i 's/^MODULES=().*/MODULES=(nvidia nvidia_modeset nvidia_uvm nvidia_drm)/' /etc/mkinitcpio.conf
mkinitcpio -P
grub-install --target=x86_64-efi --efi-directory=/efi --bootloader-id=Arch --recheck
grub-mkconfig -o /boot/grub/grub.cfg
CHROOT

  # Set both passwords non-interactively; secrets are sent through stdin, not argv.
  if ! printf 'root:%s\n%s:%s\n' "$root_password" "$username" "$user_password" | arch-chroot /mnt chpasswd; then
    unset root_password user_password
    die 'Failed to set account passwords. The base system and bootloader were installed, but passwords must be set manually from the live ISO or recovery environment.'
  fi
  unset root_password user_password

  # Ship this same script into the new system for the separate desktop/post-install phase.
  install -Dm755 "$0" /mnt/home/"$username"/arch-install.sh
  chown "$username:$username" /mnt/home/"$username"/arch-install.sh
  cat > /mnt/home/"$username"/POST-INSTALL.txt <<'POST'
After logging into the installed system for the first time, run:
  bash ~/arch-install.sh --post

The installer will let you select package groups and separately confirm the installation of AUR packages and third-party dotfiles.
POST
  chown "$username:$username" /mnt/home/"$username"/POST-INSTALL.txt

  info 'Base installation completed.'
  info "Log file: $LOG_FILE"
  warn 'Reboot the computer. Arch Linux should appear in the GRUB menu. Windows will be added if detected by os-prober. After logging in, run: bash ~/arch-install.sh --post'
  confirm 'Unmount /mnt now?' && umount -R /mnt
  confirm 'Reboot now?' && reboot
}

post_install() {
  [[ $EUID -ne 0 ]] || die 'Run post-installation as a regular user, not as root.'
  for cmd in sudo pacman; do require_cmd "$cmd"; done
  ensure_yay() {
    command -v yay >/dev/null 2>&1 && return 0
    warn 'The selected step requires yay (an AUR helper).'
    confirm 'Build and install yay now?' || return 1
    sudo pacman -S --needed base-devel git
    local tmpdir
    tmpdir="$(mktemp -d)"
    git clone https://aur.archlinux.org/yay.git "$tmpdir/yay"
    (cd "$tmpdir/yay" && makepkg -si)
    rm -rf "$tmpdir"
    command -v yay >/dev/null 2>&1
  }
  echo '=== Arch Linux: Post-installation ==='
  sudo systemctl enable --now fstrim.timer
  if confirm 'Enable the multilib repository and upgrade the system?'; then
    sudo sed -i '/^\[multilib\]/,/^Include/s/^#//' /etc/pacman.conf
    sudo pacman -Syu
  fi
  if confirm 'Install yay from the AUR?'; then
    sudo pacman -S --needed base-devel git
    local tmpdir
    tmpdir="$(mktemp -d)"
    git clone https://aur.archlinux.org/yay.git "$tmpdir/yay"
    (cd "$tmpdir/yay" && makepkg -si)
    rm -rf "$tmpdir"
  fi

  if confirm 'Install Cinnamon (X11), LightDM, and fonts?'; then
    sudo pacman -S --needed xorg-server cinnamon nemo-fileroller gnome-terminal gnome-keyring \
      lightdm lightdm-slick-greeter xdg-user-dirs lib32-nvidia-utils \
      ttf-jetbrains-mono noto-fonts noto-fonts-emoji
    sudo sed -i 's/^#greeter-session=.*/greeter-session=lightdm-slick-greeter/' /etc/lightdm/lightdm.conf
    sudo systemctl enable lightdm
  fi

  if confirm 'Install dependencies and DarkShadow dotfiles from kamwtf/kamwtflinuxmintcinnamon?'; then
    sudo pacman -S --needed python-gobject gtk3 python-cairo python-pillow python-mutagen \
      rofi cava chafa imagemagick kdeconnect papirus-icon-theme firefox
    ensure_yay || die 'Cannot install AUR themes without yay.'
    yay -S --needed whitesur-gtk-theme bibata-cursor-theme mint-y-icons
    git clone https://github.com/kamwtf/kamwtflinuxmintcinnamon.git "$HOME/rice"
    cp -rn "$HOME/rice/.local" "$HOME/rice/.config" "$HOME/rice/.themes" "$HOME/"
    chmod +x "$HOME"/.local/bin/* 2>/dev/null || true
    sed -i "s|YOUR_USER|$USER|g" "$HOME/rice/cinnamon-settings/keybindings.ini" "$HOME/.local/share/applications/darkshadow-nowplaying.desktop"
    sed -i 's|sensible-browser|firefox|' "$HOME/rice/cinnamon-settings/keybindings.ini" "$HOME/rice/rice-cinnamon.sh"
    sed -i 's|linuxmint-logo-ring-symbolic|start-here-symbolic|' "$HOME/rice/rice-cinnamon.sh"
    dconf load /org/cinnamon/desktop/keybindings/ < "$HOME/rice/cinnamon-settings/keybindings.ini"
    cat "$HOME/rice/bashrc-fetch-snippet.sh" >> "$HOME/.bashrc"
    (cd "$HOME/rice" && bash rice-cinnamon.sh)
    mkdir -p "$HOME/.themes/DarkShadow-Lutris/gtk-3.0"
    cp "$HOME/rice/lutris/gtk.css" "$HOME/.themes/DarkShadow-Lutris/gtk-3.0/gtk.css"
    sudo mkdir -p /etc/lightdm
    grep -v '^background=' "$HOME/rice/login/slick-greeter.conf" | sudo tee /etc/lightdm/slick-greeter.conf >/dev/null
    mkdir -p "$HOME/.config/autostart"
    printf '[Desktop Entry]\nType=Application\nName=rice-colours\nExec=%s/.local/bin/rice-colours --watch\n' "$HOME" > "$HOME/.config/autostart/rice-colours.desktop"
    printf '[Desktop Entry]\nType=Application\nName=clip-images\nExec=%s/.local/bin/clip-images\n' "$HOME" > "$HOME/.config/autostart/clip-images.desktop"
    warn 'Firefox user.js and chrome customizations were skipped because the profile path depends on an existing Firefox profile.'
  fi

  if confirm 'Install WireGuard and AmneziaVPN?'; then
    sudo pacman -S --needed wireguard-tools systemd-resolvconf openresolv
    ensure_yay || die 'Cannot install amneziavpn-bin without yay.'
    yay -S --needed amneziavpn-bin
  fi
  if confirm 'Install audio packages and ViPER4Linux-RE (without JamesDSP)?'; then
    sudo pacman -S --needed pavucontrol easyeffects lsp-plugins-lv2 strawberry
    ensure_yay || die 'Cannot install viper4linux-re without yay.'
    yay -S --needed viper4linux-re
    info 'Post-installation check: viper4linux and v4l-cli --status'
  fi
  if confirm 'Install gaming packages (Steam, Lutris, Wine, MangoHud)?'; then
    sudo pacman -S --needed steam lutris wine-staging winetricks vulkan-icd-loader \
      lib32-vulkan-icd-loader gamemode lib32-gamemode mangohud lib32-mangohud
  fi
  if confirm 'Install Telegram, Firefox, and Vesktop?'; then
    sudo pacman -S --needed telegram-desktop firefox
    ensure_yay || die 'Cannot install vesktop-bin without yay.'
    yay -S --needed vesktop-bin
  fi
  if confirm 'Install Android development tools and Android Studio?'; then
    sudo pacman -S --needed clang lld llvm ninja cmake ccache bc bison flex cpio pahole \
      zip unzip lz4 zstd dtc python python-pip jdk17-openjdk android-tools
    ensure_yay || die 'Cannot install repo and android-studio from the AUR without yay.'
    yay -S --needed repo android-studio
    ccache -M 50G
    grep -q 'export USE_CCACHE=1' "$HOME/.bashrc" || printf '\nexport USE_CCACHE=1\nexport CCACHE_EXEC=/usr/bin/ccache\n' >> "$HOME/.bashrc"
  fi
  info 'Selected post-installation steps completed.'
}

case "${1:-}" in
  --help|-h) usage ;;
  --post) post_install ;;
  '') install_live ;;
  *) usage; die "Unknown argument: $1" ;;
esac
