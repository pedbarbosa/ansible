#!/usr/bin/env bash
set -euo pipefail

function is_debian {
    [[ -e /etc/debian_version ]]
}

function is_macos {
    [[ "$(uname -s)" == "Darwin" ]]
}

# Setting up user as sudoer
current_user=$(whoami)
sudoers_file="/etc/sudoers.d/$current_user"
if [[ ! -f "$sudoers_file" ]]; then
    echo "Adding user '$current_user' to sudoers ..."
    echo "$current_user ALL=(ALL) NOPASSWD:ALL" | sudo tee "$sudoers_file" > /dev/null
    sudo chmod 0440 "$sudoers_file"
    if ! sudo visudo -cf "$sudoers_file"; then
        echo "Generated sudoers file is invalid, removing ..."
        sudo rm -f "$sudoers_file"
        exit 1
    fi
fi

# Check if Ansible is installed
if ! command -v ansible &> /dev/null; then
    echo "Ansible isn't installed!"
    if is_debian; then
        echo "Calling 'apt' to install Ansible ..."
        sudo apt install -y ansible sshpass
    elif is_macos; then
        if ! command -v brew &> /dev/null; then
            echo "Homebrew isn't installed, installing ..."
            /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
        fi
        echo "Calling 'brew' to install Ansible ..."
        brew install ansible
    fi
fi

# Install the collections listed in requirements.yml (a no-op once installed)
echo "Installing Ansible collections from 'requirements.yml' ..."
ansible-galaxy collection install -r requirements.yml

# Check if SSH server is set up (Debian/Ubuntu only: macOS has Remote Login)
if is_debian; then
    if ! dpkg -s openssh-server &> /dev/null; then
        echo "SSH server isn't installed, installing ..."
        sudo apt install -y openssh-server
    fi
    # Ubuntu 22.10+ starts sshd from ssh.socket, so either unit counts. With
    # several units, is-enabled and is-active succeed if any one of them does.
    if ! systemctl is-enabled --quiet ssh.socket ssh.service ||
        ! systemctl is-active --quiet ssh.socket ssh.service; then
        echo "SSH isn't enabled or running, enabling ..."
        sudo systemctl enable --now ssh
    fi
fi

# Generate a key pair
ssh_dir="$HOME/.ssh"
private_key_file="$ssh_dir/id_ed25519"
public_key_file="$private_key_file.pub"
authorized_keys_file="$ssh_dir/authorized_keys"
known_hosts_file="$ssh_dir/known_hosts"

mkdir -p "$ssh_dir"
chmod 700 "$ssh_dir"

if [[ ! -f "$private_key_file" || ! -f "$public_key_file" ]]; then
    ssh-keygen -t ed25519 -f "$private_key_file" \
        -C "$(hostname)" -N ""
fi

chmod 600 "$private_key_file"
chmod 644 "$public_key_file"

# Add the PUBLIC key to authorized_keys, never the private key
touch "$authorized_keys_file"
chmod 600 "$authorized_keys_file"

public_key=$(cat "$public_key_file")
if ! grep -qF -- "$public_key" "$authorized_keys_file"; then
    echo "$public_key" >> "$authorized_keys_file"
fi

# Set user's SSH config
if [ ! -f "$HOME/.ssh/config" ]; then
    cp files/ssh_config "$HOME/.ssh/config"
fi

# Check if localhost is defined as a host
if [ ! -f "/etc/ansible/hosts" ]; then
    sudo mkdir -p /etc/ansible
    sudo touch /etc/ansible/hosts
fi

if ! grep '127.0.0.1' /etc/ansible/hosts &> /dev/null; then
    echo "Updating Ansible hosts file ..."
    echo '127.0.0.1' | sudo tee -a /etc/ansible/hosts
fi

if is_debian; then
    playbook=ubuntu
elif is_macos; then
    playbook=mac
else
    echo "Unsupported OS, exiting ..."
    exit 1
fi

if [[ ! -f "local/secrets.yml" ]]; then
    cp local/secrets.yml.example local/secrets.yml
    echo "WARNING: The 'local/secrets.yml' has been created, please make sure it's correctly configured before running 'ansible-playbook'!"
fi

echo -e "Ansible is ready. To perform a dry-run, execute:\n\tansible-playbook -CDv $playbook.yml"
echo "To update the system replace the '-CDv' switch with just '-v'."

