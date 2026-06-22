#!/bin/bash
# Registers or revokes the pause delegate address on Market (requires AdminCap).
# After upgrade: run once with the delegate hot-wallet address so it may call
# set_symbol_status_delegate / set_vault_status_delegate without AdminCap.
# Leave the address empty to revoke delegate access (passes Option::none).

read -p "Import the env name (default: testnet): " env_name
read -p "Import gas budget (default: 1000000000): " gas_budget
read -p "Pause delegate address (hex, empty to revoke): " delegate_addr

if [ -z "$gas_budget" ]; then
       gas_budget=1000000000
fi
if [ -z "$env_name" ]; then
       env_name="testnet"
fi
deployments="../../deployments-$env_name.json"

platform=$(uname)
user_name=$(id -un)

if [ "$platform" == "Darwin" ]; then
       echo "Running on MacOS"
       config="/Users/$user_name/.sui/sui_config/$env_name-client.yaml"
else
       echo "Running on non-MacOS"
       config="/root/.sui/sui_config/$env_name-client.yaml"
fi

package=$(cat "$deployments" | jq -r ".sudo_core.upgraded_package")
admin_cap=$(cat "$deployments" | jq -r ".sudo_core.admin_cap")
market=$(cat "$deployments" | jq -r ".sudo_core.market")

if [ -z "$delegate_addr" ]; then
       option_arg="none"
else
       option_arg="some($delegate_addr)"
fi

mkdir -p ./logs

call_log=$(sui client --client.config "$config" \
       call --gas-budget "$gas_budget" \
              --package "$package" \
              --module market \
              --function set_pause_authority \
              --type-args "$package::slp::SLP" \
              --args "$admin_cap" "$market" "$option_arg")

date_suffix=$(date +"%Y%m%d_%H%M%S")
echo "$call_log" > "./logs/set_pause_authority_$date_suffix.log"

ok=$(echo "$call_log" | grep "Status: Success")
if [ -n "$ok" ]; then
    echo "set_pause_authority finished."
fi
