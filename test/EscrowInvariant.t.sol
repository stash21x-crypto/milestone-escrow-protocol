// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {MilestoneEscrow} from "../src/MilestoneEscrow.sol";
import {Test} from "forge-std/Test.sol";
import {Vm} from "forge-std/Vm.sol";

/// @notice Exercises valid ordered escrow actions for Foundry's invariant fuzzer.
contract EscrowHandler {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    address payable public constant CONTRACTOR = payable(address(0xB0B));
    uint128 public constant FIRST = 0.4 ether;
    uint128 public constant SECOND = 0.6 ether;
    uint256 public constant TOTAL = uint256(FIRST) + uint256(SECOND);

    MilestoneEscrow public immutable escrow;
    uint256 public totalFunded;
    uint256 public contractorPaid;
    uint256 public clientRefunded;
    uint256 public totalWithdrawn;
    mapping(uint256 milestoneId => uint256 count) public terminalTransitions;
    mapping(uint256 milestoneId => bool disputed) public wasDisputed;
    mapping(uint256 milestoneId => bool blockedFinalize) public disputedFinalizeBlocked;

    constructor() {
        uint128[] memory amounts = new uint128[](2);
        amounts[0] = FIRST;
        amounts[1] = SECOND;
        escrow = new MilestoneEscrow(address(this), CONTRACTOR, address(this), 3 days, amounts);
    }

    receive() external payable {}

    function fund() external {
        if (escrow.funded()) return;
        escrow.fund{value: TOTAL}();
        totalFunded += TOTAL;
    }

    function submitCurrent(bytes32 workReference) external {
        if (!escrow.funded() || escrow.cancelled()) return;
        uint256 milestoneId = escrow.nextMilestoneId();
        if (milestoneId >= escrow.milestoneCount()) return;
        if (_status(milestoneId) != MilestoneEscrow.MilestoneStatus.Pending) return;

        vm.prank(CONTRACTOR);
        escrow.submitWork(milestoneId, workReference);
    }

    function approveCurrent() external {
        if (!escrow.funded() || escrow.cancelled()) return;
        uint256 milestoneId = escrow.nextMilestoneId();
        if (milestoneId >= escrow.milestoneCount()) return;
        if (_status(milestoneId) != MilestoneEscrow.MilestoneStatus.Submitted) return;

        uint256 releasedBefore = escrow.releasedAmount();
        escrow.approveWork(milestoneId);
        contractorPaid += escrow.releasedAmount() - releasedBefore;
        _recordTerminal(milestoneId);
    }

    function disputeCurrent() external {
        if (!escrow.funded() || escrow.cancelled()) return;
        uint256 milestoneId = escrow.nextMilestoneId();
        if (milestoneId >= escrow.milestoneCount()) return;
        if (_status(milestoneId) != MilestoneEscrow.MilestoneStatus.Submitted) return;
        (,,, uint64 submittedAt,) = escrow.milestones(milestoneId);
        if (block.timestamp >= uint256(submittedAt) + escrow.reviewPeriod()) return;

        escrow.disputeWork(milestoneId);
        wasDisputed[milestoneId] = true;
        (bool success,) =
            address(escrow).call(abi.encodeCall(MilestoneEscrow.finalizeWork, (milestoneId)));
        disputedFinalizeBlocked[milestoneId] = !success;
    }

    function advancePastReviewWindow() external {
        vm.warp(block.timestamp + escrow.reviewPeriod() + 1);
    }

    function finalizeCurrent() external {
        if (!escrow.funded() || escrow.cancelled()) return;
        uint256 milestoneId = escrow.nextMilestoneId();
        if (milestoneId >= escrow.milestoneCount()) return;
        if (_status(milestoneId) != MilestoneEscrow.MilestoneStatus.Submitted) return;
        (,,, uint64 submittedAt,) = escrow.milestones(milestoneId);
        if (block.timestamp < uint256(submittedAt) + escrow.reviewPeriod()) return;

        uint256 releasedBefore = escrow.releasedAmount();
        escrow.finalizeWork(milestoneId);
        contractorPaid += escrow.releasedAmount() - releasedBefore;
        _recordTerminal(milestoneId);
    }

    function settleCurrent(uint128 awardSeed) external {
        if (!escrow.funded() || escrow.cancelled()) return;
        uint256 milestoneId = escrow.nextMilestoneId();
        if (milestoneId >= escrow.milestoneCount()) return;
        if (_status(milestoneId) != MilestoneEscrow.MilestoneStatus.Disputed) return;
        (uint128 amount,,,,) = escrow.milestones(milestoneId);
        uint128 award = uint128(uint256(awardSeed) % (uint256(amount) + 1));
        uint256 releasedBefore = escrow.releasedAmount();
        uint256 refundedBefore = escrow.refundedAmount();
        escrow.settleDispute(milestoneId, award);
        contractorPaid += escrow.releasedAmount() - releasedBefore;
        clientRefunded += escrow.refundedAmount() - refundedBefore;
        _recordTerminal(milestoneId);
    }

    function cancelRemainder() external {
        if (!escrow.funded() || escrow.cancelled()) return;
        uint256 milestoneId = escrow.nextMilestoneId();
        if (milestoneId >= escrow.milestoneCount()) return;
        if (_status(milestoneId) != MilestoneEscrow.MilestoneStatus.Pending) return;

        uint256 refundedBefore = escrow.refundedAmount();
        escrow.cancelRemaining();
        clientRefunded += escrow.refundedAmount() - refundedBefore;
        for (uint256 i = milestoneId; i < escrow.milestoneCount(); ++i) {
            _recordTerminal(i);
        }
    }

    function withdrawClient() external {
        uint256 amount = escrow.pendingWithdrawals(address(this));
        if (amount == 0) return;
        escrow.withdraw();
        totalWithdrawn += amount;
    }

    function withdrawContractor() external {
        uint256 amount = escrow.pendingWithdrawals(CONTRACTOR);
        if (amount == 0) return;
        uint256 balanceBefore = CONTRACTOR.balance;
        vm.prank(CONTRACTOR);
        escrow.withdraw();
        totalWithdrawn += CONTRACTOR.balance - balanceBefore;
    }

    function _recordTerminal(uint256 milestoneId) private {
        terminalTransitions[milestoneId] += 1;
    }

    function _status(uint256 milestoneId)
        private
        view
        returns (MilestoneEscrow.MilestoneStatus status)
    {
        (, status,,,) = escrow.milestones(milestoneId);
    }
}

contract EscrowInvariantTest is Test {
    EscrowHandler private handler;

    function setUp() public {
        handler = new EscrowHandler();
        vm.deal(address(handler), handler.TOTAL());
        targetContract(address(handler));
    }

    function invariant_EscrowBalanceEqualsUnwithdrawnFunding() public view {
        assertEq(
            address(handler.escrow()).balance + handler.totalWithdrawn(), handler.totalFunded()
        );
    }

    function invariant_NoValueIsPaidTwiceOrAboveEscrowTotal() public view {
        assertLe(handler.contractorPaid() + handler.clientRefunded(), handler.TOTAL());
        assertLe(handler.totalFunded(), handler.TOTAL());
        assertEq(handler.contractorPaid(), handler.escrow().releasedAmount());
        assertEq(handler.clientRefunded(), handler.escrow().refundedAmount());
        assertLe(
            handler.escrow().pendingWithdrawals(handler.CONTRACTOR()), handler.contractorPaid()
        );
        assertLe(handler.escrow().pendingWithdrawals(address(handler)), handler.clientRefunded());
    }

    function invariant_ReleasedAndRefundedNeverExceedTotalAmount() public view {
        assertLe(
            handler.escrow().releasedAmount() + handler.escrow().refundedAmount(),
            handler.escrow().totalAmount()
        );
    }

    function invariant_TerminalMilestonesTransitionAtMostOnce() public view {
        for (uint256 i; i < handler.escrow().milestoneCount(); ++i) {
            assertLe(handler.terminalTransitions(i), 1);
            MilestoneEscrow.MilestoneStatus status = _status(i);
            bool terminal = status == MilestoneEscrow.MilestoneStatus.Released
                || status == MilestoneEscrow.MilestoneStatus.Refunded
                || status == MilestoneEscrow.MilestoneStatus.Settled;
            assertEq(handler.terminalTransitions(i), terminal ? 1 : 0);
        }
    }

    function invariant_DisputedWorkCannotBeFinalizedAsUndisputed() public view {
        for (uint256 i; i < handler.escrow().milestoneCount(); ++i) {
            if (handler.wasDisputed(i)) {
                assertTrue(handler.disputedFinalizeBlocked(i));
                assertTrue(_status(i) != MilestoneEscrow.MilestoneStatus.Released);
            }
        }
    }

    function _status(uint256 milestoneId)
        private
        view
        returns (MilestoneEscrow.MilestoneStatus status)
    {
        (, status,,,) = handler.escrow().milestones(milestoneId);
    }
}
