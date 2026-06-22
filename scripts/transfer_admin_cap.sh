#!/bin/bash

read -p "Import the env name (default: mainnet): " env_name
read -p "Import gas budget (default: 1000000000): " gas_budget
read -p "Import the new owner address: " new_owner

if [ -z "$gas_budget" ]; then
       gas_budget=1000000000
fi
if [ -z "$env_name" ]; then
       env_name="mainnet"
fi

deployments="../../deployments-$env_name.json"

platform=$(uname)
user_name=$(id -un)

if [ "$platform" == "Darwin" ]; then
       config="/Users/$user_name/.sui/sui_config/$env_name-client.yaml"
else
       config="/root/.sui/sui_config/$env_name-client.yaml"
fi

if [ -z "$new_owner" ]; then
       echo "New owner address is required"
       exit 1
fi

package=`cat $deployments | jq -r ".sudo_core.package"`
upgraded_package=`cat $deployments | jq -r ".sudo_core.upgraded_package"`
admin_cap=`cat $deployments | jq -r ".sudo_core.admin_cap"`

# transfer admin cap to new owner
log=`sui client --client.config $config \
       call --gas-budget ${gas_budget} \
              --package ${upgraded_package} \
              --module admin \
              --function transfer_admin_cap \
              --args ${admin_cap} \
                     ${new_owner}`
echo "$log"

# Generate a date timestamp
date_suffix=$(date +"%Y%m%d_%H%M%S")

# Save transfer admin cap logs in log file
mkdir -p ./logs
echo "$log" > ./logs/transfer_admin_cap_$date_suffix.log

ok=`echo "$log" | grep "Status: Success"`
if [ -n "$ok" ]; then
       echo "Admin cap successfully transferred to $new_owner"
       
       # Update the admin_cap in deployments file
       # Note: This is optional as the admin cap object ID remains the same,
       # but the owner changes. You may want to add a new_owner field instead.
       echo "Note: Remember to update your deployments file if needed"
else
       echo "Failed to transfer admin cap"
fi