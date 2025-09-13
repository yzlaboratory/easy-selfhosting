# harden-vps

This is a hardening script for a *nix based server that can be used from any *nix based local machine, like a mac os development machine or or some linux machine. It creates an ssh key pair and turns off password based authentication via ssh config. Fail2Ban is configured to jail any unknown malicious ips that try to penetrate the ssh port. iptables and ufw is used together with a script from arter97 to generate firewall rules daily to block all known malicious IPs based on the ipsum list.

## Prerequisites

- \*nix based server
- \*nix based local machine that you use to ssh into your servers. Mac OS, Ubuntu for example. Mostly because of the expect program.

## How to use

```
cd <yourworkspacepath>
git clone https://github.com/yzlaboratory/harden-vps.git
./harden-vps/harden-vps-from-unix-machine.sh
```

## Important Note

This script uses [ufw-docker](https://github.com/chaifeng/ufw-docker#solving-ufw-and-docker-issues) to configure iptables to work with docker. This changes the ufw rule you need to add when trying to expose a docker port to the outside world. Please read how in the link provided. It is just a oneliner, yet unintuitive. Since you need to supply the docker port, not the host port on the rule.

## Considerations

Once you use this script, you can only access your server with the local machine used to run this script because of the ssh key. If you want server access from other machines aswell, you can configure this by creating ssh key pairs on another machine and copying the newly generated public key over from your machine that has access with the shh-copy-id utility.

## Future

I will at some point add a script that can be used from a local windows machine.
