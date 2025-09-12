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
echo "\nHost $NAME\n\tHostName $IP\n\tUser root\n\tIdentityFile ~/.ssh/id_ed25519_$NAME" | cat - >> ~/.ssh/config

printf '%*s\n' "${COLUMNS:-$(tput cols)}" '' | tr ' ' -
echo "SSH Connection can now be done without password. Just type 'ssh $name in your shell."
printf '%*s\n' "${COLUMNS:-$(tput cols)}" '' | tr ' ' -

#TODO
#change ssh config on server
#push ansible script to server
#install ansible on server
#play playbook