#!/usr/bin/env bash
# Interactive Arch Linux installer based on the user's arch guide.
# Run from the Arch ISO as root: bash arch-install.sh
set -Eeuo pipefail
IFS=$'\n\t'

SCRIPT_VERSION='1.2.0'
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
require_root() { [[ $EUID -eq 0 ]] || die 'Запусти скрипт от root.'; }
require_cmd() { command -v "$1" >/dev/null 2>&1 || die "Не найдена команда: $1"; }

usage() {
  cat <<USAGE
Arch Guide Installer v${SCRIPT_VERSION}

Использование:
  bash arch-install.sh          Интерактивная установка из Arch ISO
  bash arch-install.sh --post   Постустановка из установленной системы (от обычного пользователя)
  bash arch-install.sh --help   Эта справка

ВНИМАНИЕ: установка форматирует выбранный Linux-раздел и выбранный раздел /boot.
Существующий ESP, монтируемый в /efi, не форматируется. Используется GRUB для UEFI.
USAGE
}

configure_fast_mirrors() {
  local country tmp_mirrorlist
  read -r -p 'Страна для поиска зеркал Reflector [Russia]: ' country
  country=${country:-Russia}

  if ! command -v reflector >/dev/null 2>&1; then
    info 'Reflector не найден. Устанавливаю его в Live-среду...'
    pacman -Sy --needed --noconfirm reflector || {
      warn 'Не удалось установить Reflector. Будут использованы текущие зеркала.'
      return 0
    }
  fi

  tmp_mirrorlist="$(mktemp /tmp/arch-mirrorlist.XXXXXX)"
  info "Поиск быстрых HTTPS-зеркал для страны: $country ..."
  if reflector --country "$country" --protocol https --latest 20 \
      --sort rate --connection-timeout 5 --download-timeout 10 \
      --save "$tmp_mirrorlist" && grep -qE '^Server[[:space:]]*=' "$tmp_mirrorlist"; then
    cp "$tmp_mirrorlist" /etc/pacman.d/mirrorlist
    rm -f "$tmp_mirrorlist"
    info 'Список зеркал обновлён. Первые выбранные зеркала:'
    grep -E '^Server[[:space:]]*=' /etc/pacman.d/mirrorlist | head -n 5
  else
    rm -f "$tmp_mirrorlist"
    warn 'Reflector не смог получить подходящие зеркала; исходный mirrorlist сохранён.'
    confirm 'Продолжить с текущими зеркалами?' || die 'Остановка до форматирования разделов.'
  fi
}

select_disk() {
  echo 'Доступные диски:' >&2
  lsblk -dpno NAME,SIZE,MODEL,TYPE | awk '$4 == "disk"' >&2
  local disk
  read -r -p 'Диск с подготовленными разделами (например /dev/nvme0n1): ' disk
  [[ -b "$disk" ]] || die "Это не блочное устройство: $disk"
  printf '%s' "$disk"
}

select_partition() {
  local prompt="$1" disk="$2" part
  echo "Разделы диска $disk:" >&2
  lsblk -pno NAME,SIZE,FSTYPE,PARTTYPE,MOUNTPOINTS "$disk" >&2
  read -r -p "$prompt: " part
  [[ -b "$part" ]] || die "Раздел не найден: $part"
  [[ "$part" != "$disk" ]] || die 'Нужно указать раздел, а не весь диск.'
  printf '%s' "$part"
}

install_live() {
  require_root
  for cmd in pacstrap arch-chroot genfstab lsblk blkid mkfs.fat mkfs.xfs; do require_cmd "$cmd"; done
  [[ -d /sys/firmware/efi ]] || die 'Live ISO загружен не в UEFI-режиме. Перезагрузи флешку в UEFI.'

  echo '=== Arch Linux: интерактивная установка ==='
  warn 'Скрипт рассчитан на UEFI, XFS, GRUB, NVIDIA и схему разделов из твоего гайда.'
  warn 'Он НЕ создаёт разделы автоматически. Подготовь их заранее через cfdisk.'
  local disk root_part boot_part esp_part username hostname timezone root_uuid
  disk="$(select_disk)"
  root_part="$(select_partition 'Корневой раздел для XFS (например /dev/nvme0n1p6)' "$disk")"
  boot_part="$(select_partition 'Раздел /boot (FAT32, например /dev/nvme0n1p5)' "$disk")"
  esp_part="$(select_partition 'Существующий EFI System Partition для /efi (например /dev/nvme0n1p1)' "$disk")"

  [[ "$root_part" != "$boot_part" && "$root_part" != "$esp_part" && "$boot_part" != "$esp_part" ]] || die 'Нельзя использовать один раздел для нескольких точек монтирования.'
  local disk_name root_parent boot_parent esp_parent esp_fs
  disk_name="$(basename "$disk")"
  root_parent="$(lsblk -no PKNAME "$root_part" | xargs)"
  boot_parent="$(lsblk -no PKNAME "$boot_part" | xargs)"
  esp_parent="$(lsblk -no PKNAME "$esp_part" | xargs)"
  [[ "$root_parent" == "$disk_name" && "$boot_parent" == "$disk_name" && "$esp_parent" == "$disk_name" ]] || die 'Все три выбранных раздела должны принадлежать выбранному диску.'
  esp_fs="$(blkid -s TYPE -o value "$esp_part" 2>/dev/null || true)"
  [[ "$esp_fs" == 'vfat' ]] || die "Раздел /efi должен быть существующим FAT ESP (сейчас: ${esp_fs:-неизвестно}). Он не будет форматироваться."
  echo
  echo 'Будут использованы:'
  printf '  Диск:       %s\n  /:          %s (будет отформатирован в XFS)\n  /boot:      %s (будет отформатирован в FAT32)\n  /efi:       %s (содержимое сохранится)\n' "$disk" "$root_part" "$boot_part" "$esp_part"
  warn 'Проверь, что /efi — именно существующий ESP Windows/UEFI. Его форматировать нельзя.'
  confirm 'Продолжить? Это уничтожит данные на разделах / и /boot' || die 'Отменено пользователем.'

  read -r -p 'Имя пользователя для обычной учётной записи [user]: ' username
  username=${username:-user}
  [[ "$username" =~ ^[a-z_][a-z0-9_-]*\$?$ ]] || die 'Некорректное имя пользователя.'
  read -r -p 'Имя компьютера [arch-pc]: ' hostname
  hostname=${hostname:-arch-pc}
  [[ "$hostname" =~ ^[a-zA-Z0-9][a-zA-Z0-9.-]*$ ]] || die 'Некорректное имя компьютера.'
  read -r -p 'Часовой пояс [Europe/Moscow]: ' timezone
  timezone=${timezone:-Europe/Moscow}
  [[ -e "/usr/share/zoneinfo/$timezone" ]] || die "Неизвестный часовой пояс: $timezone"

  # Select working mirrors before any destructive formatting and before pacstrap.
  configure_fast_mirrors

  info 'Форматирование выбранных разделов...'
  mkfs.fat -F 32 "$boot_part"
  mkfs.xfs -f "$root_part"
  mount "$root_part" /mnt
  mkdir -p /mnt/boot /mnt/efi
  mount "$boot_part" /mnt/boot
  mount "$esp_part" /mnt/efi

  info 'Установка базовой системы...'
  pacstrap -K /mnt \
    base linux linux-firmware intel-ucode xfsprogs dosfstools zram-generator \
    nvidia-open nvidia-utils nvidia-settings networkmanager \
    pipewire pipewire-pulse wireplumber base-devel git nano sudo grub efibootmgr os-prober fuse3
  genfstab -U /mnt >> /mnt/etc/fstab

  root_uuid="$(blkid -s PARTUUID -o value "$root_part")"
  [[ -n "$root_uuid" ]] || die 'Не удалось получить PARTUUID корневого раздела.'
  export INSTALL_USERNAME="$username" INSTALL_HOSTNAME="$hostname" INSTALL_TIMEZONE="$timezone" INSTALL_ROOT_PARTUUID="$root_uuid"
  export INSTALL_BOOT_PART="$boot_part"

  info 'Настройка системы внутри arch-chroot...'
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

passwd
useradd -m -G wheel,video,audio -s /bin/bash "$INSTALL_USERNAME"
passwd "$INSTALL_USERNAME"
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

  # Ship this same script into the new system for the separate desktop/post-install phase.
  install -Dm755 "$0" /mnt/home/"$username"/arch-install.sh
  chown "$username:$username" /mnt/home/"$username"/arch-install.sh
  cat > /mnt/home/"$username"/POST-INSTALL.txt <<'POST'
После первого входа в установленную систему выполни:
  bash ~/arch-install.sh --post

Скрипт предложит выбрать наборы пакетов и отдельно подтвердить установку AUR-пакетов и сторонних dotfiles.
POST
  chown "$username:$username" /mnt/home/"$username"/POST-INSTALL.txt

  info 'Базовая установка завершена.'
  info "Лог: $LOG_FILE"
  warn 'Перезагрузи компьютер. В меню GRUB должен появиться Arch Linux; Windows будет добавлена, если os-prober её обнаружит. После входа пользователя выполни: bash ~/arch-install.sh --post'
  confirm 'Размонтировать /mnt сейчас?' && umount -R /mnt
  confirm 'Перезагрузить компьютер сейчас?' && reboot
}

post_install() {
  [[ $EUID -ne 0 ]] || die 'Постустановку запускай от обычного пользователя, не от root.'
  for cmd in sudo pacman; do require_cmd "$cmd"; done
  ensure_yay() {
    command -v yay >/dev/null 2>&1 && return 0
    warn 'Для выбранного этапа нужен yay (AUR helper).'
    confirm 'Собрать и установить yay сейчас?' || return 1
    sudo pacman -S --needed base-devel git
    local tmpdir
    tmpdir="$(mktemp -d)"
    git clone https://aur.archlinux.org/yay.git "$tmpdir/yay"
    (cd "$tmpdir/yay" && makepkg -si)
    rm -rf "$tmpdir"
    command -v yay >/dev/null 2>&1
  }
  echo '=== Arch Linux: постустановка ==='
  sudo systemctl enable --now fstrim.timer
  if confirm 'Включить репозиторий multilib и обновить систему?'; then
    sudo sed -i '/^\[multilib\]/,/^Include/s/^#//' /etc/pacman.conf
    sudo pacman -Syu
  fi
  if confirm 'Установить yay из AUR?'; then
    sudo pacman -S --needed base-devel git
    local tmpdir
    tmpdir="$(mktemp -d)"
    git clone https://aur.archlinux.org/yay.git "$tmpdir/yay"
    (cd "$tmpdir/yay" && makepkg -si)
    rm -rf "$tmpdir"
  fi

  if confirm 'Установить Cinnamon (X11), LightDM и шрифты?'; then
    sudo pacman -S --needed xorg-server cinnamon nemo-fileroller gnome-terminal gnome-keyring \
      lightdm lightdm-slick-greeter xdg-user-dirs lib32-nvidia-utils \
      ttf-jetbrains-mono noto-fonts noto-fonts-emoji
    sudo sed -i 's/^#greeter-session=.*/greeter-session=lightdm-slick-greeter/' /etc/lightdm/lightdm.conf
    sudo systemctl enable lightdm
  fi

  if confirm 'Установить зависимости и dotfiles DarkShadow из kamwtf/kamwtflinuxmintcinnamon?'; then
    sudo pacman -S --needed python-gobject gtk3 python-cairo python-pillow python-mutagen \
      rofi cava chafa imagemagick kdeconnect papirus-icon-theme firefox
    ensure_yay || die 'Без yay невозможно установить AUR-темы.'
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
    warn 'Firefox user.js/chrome пропущены: путь профиля зависит от уже созданного профиля Firefox.'
  fi

  if confirm 'Установить WireGuard и AmneziaVPN?'; then
    sudo pacman -S --needed wireguard-tools systemd-resolvconf openresolv
    ensure_yay || die 'Без yay невозможно установить amneziavpn-bin.'
    yay -S --needed amneziavpn-bin
  fi
  if confirm 'Установить аудиопакеты и ViPER4Linux-RE (без JamesDSP)?'; then
    sudo pacman -S --needed pavucontrol easyeffects lsp-plugins-lv2 strawberry
    ensure_yay || die 'Без yay невозможно установить viper4linux-re.'
    yay -S --needed viper4linux-re
    info 'Проверка после установки: viper4linux и v4l-cli --status'
  fi
  if confirm 'Установить игровые пакеты Steam/Lutris/Wine/MangoHud?'; then
    sudo pacman -S --needed steam lutris wine-staging winetricks vulkan-icd-loader \
      lib32-vulkan-icd-loader gamemode lib32-gamemode mangohud lib32-mangohud
  fi
  if confirm 'Установить Telegram, Firefox и Vesktop?'; then
    sudo pacman -S --needed telegram-desktop firefox
    ensure_yay || die 'Без yay невозможно установить vesktop-bin.'
    yay -S --needed vesktop-bin
  fi
  if confirm 'Установить инструменты Android-разработки и Android Studio?'; then
    sudo pacman -S --needed clang lld llvm ninja cmake ccache bc bison flex cpio pahole \
      zip unzip lz4 zstd dtc python python-pip jdk17-openjdk android-tools
    ensure_yay || die 'Без yay невозможно установить repo и android-studio из AUR.'
    yay -S --needed repo android-studio
    ccache -M 50G
    grep -q 'export USE_CCACHE=1' "$HOME/.bashrc" || printf '\nexport USE_CCACHE=1\nexport CCACHE_EXEC=/usr/bin/ccache\n' >> "$HOME/.bashrc"
  fi
  info 'Выбранные этапы постустановки завершены.'
}

case "${1:-}" in
  --help|-h) usage ;;
  --post) post_install ;;
  '') install_live ;;
  *) usage; die "Неизвестный аргумент: $1" ;;
esac
