#!/bin/sh
echo "crypto-step: rmmod crypto-hw-eip93" > /dev/kmsg
rmmod crypto-hw-eip93
