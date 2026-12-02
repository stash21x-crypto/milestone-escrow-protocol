// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console2} from "forge-std/Script.sol";
import {MilestoneEscrow} from "../src/MilestoneEscrow.sol";

/// @title MilestoneEscrow deployment script
/// @notice Deploys a MilestoneEscrow using environment configuration.
contract DeployMilestoneEscrow is Script {
    error InvalidMilestoneAmounts();

    /// @notice Deploys the escrow and logs the resulting contract address.
    /// @dev Requires CLIENT_ADDRESS, CONTRACTOR_ADDRESS, RESOLVER_ADDRESS, REVIEW_PERIOD,
    /// MILESTONE_AMOUNTS, and PRIVATE_KEY.
    function run() external returns (MilestoneEscrow escrow) {
        address client = vm.envAddress("CLIENT_ADDRESS");
        address payable contractor = payable(vm.envAddress("CONTRACTOR_ADDRESS"));
        address resolver = vm.envAddress("RESOLVER_ADDRESS");
        uint64 reviewPeriod = uint64(vm.envUint("REVIEW_PERIOD"));
        uint128[] memory milestoneAmounts =
            _parseMilestoneAmounts(vm.envString("MILESTONE_AMOUNTS"));

        vm.startBroadcast();
        escrow = new MilestoneEscrow(client, contractor, resolver, reviewPeriod, milestoneAmounts);
        vm.stopBroadcast();

        console2.log("MilestoneEscrow deployed at:", address(escrow));
    }

    /// @dev Parses a comma-separated decimal list such as "1000000000000000000,250000000000000000".
    function _parseMilestoneAmounts(string memory csv)
        private
        pure
        returns (uint128[] memory amounts)
    {
        bytes memory input = bytes(csv);
        if (input.length == 0) revert InvalidMilestoneAmounts();

        uint256 count = 1;
        for (uint256 i; i < input.length; i++) {
            if (input[i] == ",") ++count;
        }

        amounts = new uint128[](count);
        uint256 amountIndex;
        uint256 value;

        for (uint256 i; i <= input.length; ++i) {
            if (i == input.length || input[i] == ",") {
                if (value == 0 || amountIndex >= amounts.length) {
                    revert InvalidMilestoneAmounts();
                }
                if (value > type(uint128).max) revert InvalidMilestoneAmounts();

                amounts[amountIndex++] = uint128(value);
                value = 0;
            } else {
                uint8 character = uint8(input[i]);
                if (character < 48 || character > 57) revert InvalidMilestoneAmounts();
                value = value * 10 + (character - 48);
            }
        }

        if (amountIndex != count) revert InvalidMilestoneAmounts();
    }
}
