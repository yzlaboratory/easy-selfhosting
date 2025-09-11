echo "You can copy your clipboard as inputs with SHIFT+INSERT"
read -p "Please enter the IP belonging to your VPS: " IP

printf '%*s\n' "${COLUMNS:-$(tput cols)}" '' | tr ' ' -
echo "Generating ssh keys:"
printf '%*s\n' "${COLUMNS:-$(tput cols)}" '' | tr ' ' -

ssh-keygen -R $IP
ssh-keygen -t ed25519 -f ~/.ssh/id_ed25519_easy_selfhosting_vm_key -N "" -C "rsa key pair created with easy-selfhosting script for hardening your vm"

printf '%*s\n' "${COLUMNS:-$(tput cols)}" '' | tr ' ' -
echo "I will now attempt to ssh into your VPS. If prompted, enter password. If prompted to change said password, you can do that aswell. Remember this new password. Password strength does not matter since I will disable password auth afterwards. But you will need this password one more time."
printf '%*s\n' "${COLUMNS:-$(tput cols)}" '' | tr ' ' -

ssh -o StrictHostKeyChecking=accept-new root@$IP "test; test;exit"

printf '%*s\n' "${COLUMNS:-$(tput cols)}" '' | tr ' ' -
echo "SSH Connection was successful. Attempting to copy ssh key to server. Password input required again."
printf '%*s\n' "${COLUMNS:-$(tput cols)}" '' | tr ' ' -

ssh-copy-id -i ~/.ssh/id_ed25519_easy_selfhosting_vm_key root@$IP

touch ~/.ssh/config

echo -e "Host easy-selfhosting\n\tHostName $IP\n\tUser root\n\tIdentityFile ~/.ssh/id_ed25519_easy_selfhosting_vm_key" | cat - > ~/.ssh/config

printf '%*s\n' "${COLUMNS:-$(tput cols)}" '' | tr ' ' -
echo "SSH Connection can now be done without password. Just type 'ssh easy-selfhosting' in your shell."
printf '%*s\n' "${COLUMNS:-$(tput cols)}" '' | tr ' ' -







##teaishdasdoihi
#thisisjusttrashcode
echo -en 'sAejdPjXKpAcvpTRr9Aq\n12345678\n12345678\n' | ssh -tt -o StrictHostKeyChecking=accept-new root@65.21.52.84

ssh -tt -o StrictHostKeyChecking=accept-new root@65.21.52.84 <<EOF
sAejdPjXKpAcvpTRr9Aq && 12345678
sleep 1
12345678
EOF <<EOF
12345678
EOF

ssh -tt -o StrictHostKeyChecking=accept-new root@65.21.52.84 <<EOF
#!/usr/bin/expect
expect "Current password:" 
send "sAejdPjXKpAcvpTRr9Aq\r"
expect "New password: " 
send "12345678\r"
EOF
#terasd