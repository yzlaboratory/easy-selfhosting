echo "You can copy your clipboard as inputs with SHIFT+INSERT"
read -p "Please enter the IP belonging to your VPS: " IP
if [[ -z $IP ]]; then
 echo "IP must not be empty"
 exit 1
fi
read -p "Please enter the Password belonging to your VPS: " PASSWORD
if [[ -z $PASSWORD ]]; then
 echo "Password must not be empty"
 exit 1
fi
read -p "Please enter the Name you associate with your VPS. This name will be reflected in your ssh config and in the key names. Make sure to pick a unique name, otherwise it will break your ssh config.: " NAME
if [[ -z $NAME ]]; then
 echo "Name must not be empty"
 exit 1
fi

printf '%*s\n' "${COLUMNS:-$(tput cols)}" '' | tr ' ' -
echo "Generating ssh keys:"
printf '%*s\n' "${COLUMNS:-$(tput cols)}" '' | tr ' ' -

ssh-keygen -R $IP
ssh-keygen -t ed25519 -f ~/.ssh/id_ed25519_$NAME -N "" -C "rsa key pair created with easy-selfhosting script for hardening your vm"

printf '%*s\n' "${COLUMNS:-$(tput cols)}" '' | tr ' ' -
echo "I will now attempt to ssh into your VPS. In case VPS Provider forces root password change on first login, password will be changed to 12345678. Dont worry, we will disable password auth afterwards"
printf '%*s\n' "${COLUMNS:-$(tput cols)}" '' | tr ' ' -

export ip=$IP
export password=$PASSWORD
/usr/bin/expect -c '
set ip $env(ip)
unset env(ip)
set password $env(password)
unset env(password)
spawn ssh -o StrictHostKeyChecking=accept-new root@$ip
expect "password: "
send "$password\r"
expect {
    "Current password: " {
        send "$password\r"
        exp_continue
    }
    "New password: " {
        send "12345678\r"
        exp_continue
    }
    "Retype new password: " {
        send "12345678\r"
        exp_continue
    }
    "~#" {
        send "exit\r"
    }
}
'

printf '%*s\n' "${COLUMNS:-$(tput cols)}" '' | tr ' ' -
echo "SSH Connection was successful. Attempting to copy ssh key to server. Password input required again."
printf '%*s\n' "${COLUMNS:-$(tput cols)}" '' | tr ' ' -


export ip=$IP
export name=$NAME
export home=/Users/$USER/
/usr/bin/expect -c '
set ip $env(ip)
unset env(ip) 
set name $env(name)
unset env(name)
set home $env(home)
unset env(home)
spawn ssh-copy-id -i $home.ssh/id_ed25519_$name root@$ip
expect "password: "
send "12345678\r"
interact
exit 0
'

touch ~/.ssh/config
echo "\nHost $NAME\n\tHostName $IP\n\tUser root\n\tIdentityFile ~/.ssh/id_ed25519_$NAME\n\tAddKeysToAgent yes" | cat - >> ~/.ssh/config

printf '%*s\n' "${COLUMNS:-$(tput cols)}" '' | tr ' ' -
echo "SSH Connection can now be done without password. Just type 'ssh $name in your shell."
printf '%*s\n' "${COLUMNS:-$(tput cols)}" '' | tr ' ' -

ssh $name <<-EOF
cat <<-EOF2 >> /etc/ssh/sshd_config
Protocol 2
MaxAuthTries 3
PermitRootLogin yes
PasswordAuthentication no
PubkeyAuthentication yes
AuthenticationMethods publickey
KbdInteractiveAuthentication no
X11Forwarding no
EOF2
printf '%*s\n' "${COLUMNS:-$(tput cols)}" '' | tr ' ' -
echo "SSH Config on the server changed to disallow password auth."
printf '%*s\n' "${COLUMNS:-$(tput cols)}" '' | tr ' ' -
printf '%*s\n' "${COLUMNS:-$(tput cols)}" '' | tr ' ' -
echo "Installing iptables and ufw next."
printf '%*s\n' "${COLUMNS:-$(tput cols)}" '' | tr ' ' -
sudo apt-get update
sudo DEBIAN_FRONTEND="noninteractive" apt-get upgrade -y
sudo DEBIAN_FRONTEND="noninteractive" apt-get install iptables ipset ufw cron curl wget rsyslog -y
printf '%*s\n' "${COLUMNS:-$(tput cols)}" '' | tr ' ' -
echo "Configuring UFW next."
printf '%*s\n' "${COLUMNS:-$(tput cols)}" '' | tr ' ' -
sudo ufw allow 22/tcp comment "OpenSSH"
sudo ufw --force enable
cat <<-EOF3 >> /etc/ufw/after.rules
# BEGIN UFW AND DOCKER
*filter
:ufw-user-forward - [0:0]
:ufw-docker-logging-deny - [0:0]
:DOCKER-USER - [0:0]
-A DOCKER-USER -j ufw-user-forward

-A DOCKER-USER -j RETURN -s 10.0.0.0/8
-A DOCKER-USER -j RETURN -s 172.16.0.0/12
-A DOCKER-USER -j RETURN -s 192.168.0.0/16

-A DOCKER-USER -p udp -m udp --sport 53 --dport 1024:65535 -j RETURN

-A DOCKER-USER -j ufw-docker-logging-deny -p tcp -m tcp --tcp-flags FIN,SYN,RST,ACK SYN -d 192.168.0.0/16
-A DOCKER-USER -j ufw-docker-logging-deny -p tcp -m tcp --tcp-flags FIN,SYN,RST,ACK SYN -d 10.0.0.0/8
-A DOCKER-USER -j ufw-docker-logging-deny -p tcp -m tcp --tcp-flags FIN,SYN,RST,ACK SYN -d 172.16.0.0/12
-A DOCKER-USER -j ufw-docker-logging-deny -p udp -m udp --dport 0:32767 -d 192.168.0.0/16
-A DOCKER-USER -j ufw-docker-logging-deny -p udp -m udp --dport 0:32767 -d 10.0.0.0/8
-A DOCKER-USER -j ufw-docker-logging-deny -p udp -m udp --dport 0:32767 -d 172.16.0.0/12

-A DOCKER-USER -j RETURN

-A ufw-docker-logging-deny -m limit --limit 3/min --limit-burst 10 -j LOG --log-prefix "[UFW DOCKER BLOCK] "
-A ufw-docker-logging-deny -j DROP

COMMIT
# END UFW AND DOCKER
EOF3
printf '%*s\n' "${COLUMNS:-$(tput cols)}" '' | tr ' ' -
echo "Installed ufw and iptables. UFW configured for Docker."
printf '%*s\n' "${COLUMNS:-$(tput cols)}" '' | tr ' ' -

sudo wget https://gist.githubusercontent.com/arter97/2b71e193700ab002c75d1e5a0e7da6dc/raw/firewall.sh -O /opt/firewall.sh
sudo chmod 755 /opt/firewall.sh
sudo /opt/firewall.sh
sudo crontab <<-EOF4
    @reboot /opt/firewall.sh
    0 5 * * * /opt/firewall.sh
EOF4
printf '%*s\n' "${COLUMNS:-$(tput cols)}" '' | tr ' ' -
echo "Malicious ips banned via firewall, list updated daily via cronjob."
printf '%*s\n' "${COLUMNS:-$(tput cols)}" '' | tr ' ' -
sudo DEBIAN_FRONTEND="noninteractive" apt-get install fail2ban rsyslog -y
cat <<-EOF5 >> /etc/fail2ban/jail.local
[DEFAULT]
bantime = 1d
findtime = 15m
maxretry = 3
backend = auto

[sshd]
port = 22
EOF5
printf '%*s\n' "${COLUMNS:-$(tput cols)}" '' | tr ' ' -
echo "Fail2Ban configured."
printf '%*s\n' "${COLUMNS:-$(tput cols)}" '' | tr ' ' -
printf '%*s\n' "${COLUMNS:-$(tput cols)}" '' | tr ' ' -
echo "Now restarting ufw and ssh on VPS"
printf '%*s\n' "${COLUMNS:-$(tput cols)}" '' | tr ' ' -
sudo systemctl restart ssh
printf '%*s\n' "${COLUMNS:-$(tput cols)}" '' | tr ' ' -
echo "SSH restarted"
printf '%*s\n' "${COLUMNS:-$(tput cols)}" '' | tr ' ' -
sudo systemctl restart ufw
printf '%*s\n' "${COLUMNS:-$(tput cols)}" '' | tr ' ' -
echo "UFW restarted"
printf '%*s\n' "${COLUMNS:-$(tput cols)}" '' | tr ' ' -
printf '%*s\n' "${COLUMNS:-$(tput cols)}" '' | tr ' ' -
echo "Upgrading packages again"
printf '%*s\n' "${COLUMNS:-$(tput cols)}" '' | tr ' ' -
sudo DEBIAN_FRONTEND="noninteractive" apt-get upgrade -y
printf '%*s\n' "${COLUMNS:-$(tput cols)}" '' | tr ' ' -
echo "Server successfully hardened, use 'ssh $NAME' to ssh in. This will work only from the local machine you just used to run the script."
printf '%*s\n' "${COLUMNS:-$(tput cols)}" '' | tr ' ' -
EOF