// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {MilestoneEscrow} from "../src/MilestoneEscrow.sol";
import {Test} from "forge-std/Test.sol";

contract MilestoneEscrowTest is Test {
    address private constant CLIENT = address(0xA11CE);
    address payable private constant CONTRACTOR = payable(address(0xB0B));
    uint128 private constant FIRST = 0.4 ether;
    uint128 private constant SECOND = 0.6 ether;
    uint256 private constant TOTAL = uint256(FIRST) + uint256(SECOND);
    address private constant RESOLVER = address(0xDEC1DE);
    uint64 private constant REVIEW_PERIOD = 3 days;

    MilestoneEscrow private escrow;

    function setUp() public {
        escrow = _newEscrow();
        vm.deal(CLIENT, 10 ether);
    }

    function testFullLifecyclePaysEachMilestoneOnceInOrder() public {
        _fund(TOTAL);
        assertEq(address(escrow).balance, TOTAL);

        bytes32 firstHash = keccak256("first milestone");
        vm.prank(CONTRACTOR);
        escrow.submitWork(0, firstHash);
        assertEq(uint256(_status(0)), uint256(MilestoneEscrow.MilestoneStatus.Submitted));
        assertEq(_workHash(0), firstHash);

        uint256 contractorBefore = CONTRACTOR.balance;
        vm.prank(CLIENT);
        escrow.approveWork(0);
        assertEq(CONTRACTOR.balance, contractorBefore);
        assertEq(escrow.pendingWithdrawals(CONTRACTOR), FIRST);
        assertEq(escrow.releasedAmount(), FIRST);
        assertEq(escrow.nextMilestoneId(), 1);

        vm.prank(CONTRACTOR);
        escrow.submitWork(1, keccak256("second milestone"));
        vm.prank(CLIENT);
        escrow.approveWork(1);

        assertEq(CONTRACTOR.balance, contractorBefore);
        assertEq(escrow.pendingWithdrawals(CONTRACTOR), TOTAL);
        assertEq(address(escrow).balance, TOTAL);
        assertEq(escrow.releasedAmount(), TOTAL);
        assertEq(escrow.refundedAmount(), 0);
        assertEq(escrow.nextMilestoneId(), 2);
    }

    function testFundingMustEqualSumOfMilestones() public {
        vm.prank(CLIENT);
        vm.expectRevert(MilestoneEscrow.IncorrectPayment.selector);
        escrow.fund{value: TOTAL - 1}();
    }

    function testOnlyClientCanFund() public {
        vm.expectRevert(MilestoneEscrow.NotClient.selector);
        escrow.fund{value: TOTAL}();
    }

    function testCannotFundTwice() public {
        _fund(TOTAL);
        vm.prank(CLIENT);
        vm.expectRevert(MilestoneEscrow.AlreadyFunded.selector);
        escrow.fund{value: TOTAL}();
    }

    function testFuzz_FundingRequiresExactTotal(uint256 sentAmount) public {
        sentAmount = bound(sentAmount, 0, TOTAL * 2);
        vm.prank(CLIENT);

        if (sentAmount == TOTAL) {
            escrow.fund{value: sentAmount}();
            assertTrue(escrow.funded());
            assertEq(address(escrow).balance, TOTAL);
        } else {
            vm.expectRevert(MilestoneEscrow.IncorrectPayment.selector);
            escrow.fund{value: sentAmount}();
            assertFalse(escrow.funded());
            assertEq(address(escrow).balance, 0);
        }
    }

    function testCannotSubmitBeforeFunding() public {
        vm.prank(CONTRACTOR);
        vm.expectRevert(MilestoneEscrow.NotFunded.selector);
        escrow.submitWork(0, keccak256("work"));
    }

    function testOnlyContractorCanSubmit() public {
        _fund(TOTAL);
        vm.prank(CLIENT);
        vm.expectRevert(MilestoneEscrow.NotContractor.selector);
        escrow.submitWork(0, keccak256("work"));
    }

    function testCannotSkipMilestone() public {
        _fund(TOTAL);
        vm.prank(CONTRACTOR);
        vm.expectRevert(MilestoneEscrow.OutOfOrder.selector);
        escrow.submitWork(1, keccak256("second first"));
    }

    function testCannotApproveUnsubmittedMilestone() public {
        _fund(TOTAL);
        vm.prank(CLIENT);
        vm.expectRevert(MilestoneEscrow.WrongMilestoneStatus.selector);
        escrow.approveWork(0);
    }

    function testOnlyClientCanApprove() public {
        _submit(0);
        vm.prank(CONTRACTOR);
        vm.expectRevert(MilestoneEscrow.NotClient.selector);
        escrow.approveWork(0);
    }

    function testCannotApproveSameMilestoneTwice() public {
        _submit(0);
        vm.prank(CLIENT);
        escrow.approveWork(0);
        vm.prank(CLIENT);
        vm.expectRevert(MilestoneEscrow.OutOfOrder.selector);
        escrow.approveWork(0);
    }

    function testDisputeAllowedJustBeforeDeadline() public {
        _submit(0);
        (,,, uint64 submittedAt,) = escrow.milestones(0);
        vm.warp(uint256(submittedAt) + REVIEW_PERIOD - 1);
        vm.prank(CLIENT);
        escrow.disputeWork(0);
        assertEq(uint256(_status(0)), uint256(MilestoneEscrow.MilestoneStatus.Disputed));
    }

    function testDisputeRejectedAtDeadline() public {
        _submit(0);
        (,,, uint64 submittedAt,) = escrow.milestones(0);
        vm.warp(uint256(submittedAt) + REVIEW_PERIOD);
        vm.prank(CLIENT);
        vm.expectRevert(MilestoneEscrow.ReviewPeriodExpired.selector);
        escrow.disputeWork(0);
    }

    function testFinalizeRejectedJustBeforeDeadline() public {
        _submit(0);
        (,,, uint64 submittedAt,) = escrow.milestones(0);
        vm.warp(uint256(submittedAt) + REVIEW_PERIOD - 1);
        vm.expectRevert(MilestoneEscrow.ReviewPeriodActive.selector);
        escrow.finalizeWork(0);
    }

    function testAnyoneCanFinalizeAtAndAfterDeadline() public {
        _submit(0);
        (,,, uint64 submittedAt,) = escrow.milestones(0);
        vm.warp(uint256(submittedAt) + REVIEW_PERIOD);
        vm.prank(address(0xCAFE));
        escrow.finalizeWork(0);
        assertEq(escrow.pendingWithdrawals(CONTRACTOR), FIRST);

        vm.prank(CONTRACTOR);
        escrow.submitWork(1, keccak256("second"));
        (,,, submittedAt,) = escrow.milestones(1);
        vm.warp(uint256(submittedAt) + REVIEW_PERIOD + 1);
        vm.prank(address(0xCAFE));
        escrow.finalizeWork(1);
        assertEq(escrow.pendingWithdrawals(CONTRACTOR), TOTAL);
    }

    function testResolverSettlementPaysAwardAndRefundsRemainder() public {
        _submit(0);
        vm.prank(CLIENT);
        escrow.disputeWork(0);
        uint256 contractorBefore = CONTRACTOR.balance;
        uint256 clientBefore = CLIENT.balance;

        vm.prank(RESOLVER);
        escrow.settleDispute(0, uint128(FIRST / 2));

        assertEq(CONTRACTOR.balance, contractorBefore);
        assertEq(CLIENT.balance, clientBefore);
        assertEq(escrow.pendingWithdrawals(CONTRACTOR), FIRST / 2);
        assertEq(escrow.pendingWithdrawals(CLIENT), FIRST / 2);
        assertEq(escrow.releasedAmount(), FIRST / 2);
        assertEq(escrow.refundedAmount(), FIRST / 2);
        (,,,, uint128 award) = escrow.milestones(0);
        assertEq(award, FIRST / 2);
        assertEq(uint256(_status(0)), uint256(MilestoneEscrow.MilestoneStatus.Settled));
    }

    function testClientCanCancelAllMilestonesBeforeWork() public {
        _fund(TOTAL);
        uint256 beforeRefund = CLIENT.balance;
        vm.prank(CLIENT);
        escrow.cancelRemaining();

        assertEq(CLIENT.balance, beforeRefund);
        assertEq(escrow.pendingWithdrawals(CLIENT), TOTAL);
        assertEq(address(escrow).balance, TOTAL);
        assertTrue(escrow.cancelled());
        assertEq(escrow.refundedAmount(), TOTAL);
        assertEq(uint256(_status(0)), uint256(MilestoneEscrow.MilestoneStatus.Refunded));
        assertEq(uint256(_status(1)), uint256(MilestoneEscrow.MilestoneStatus.Refunded));
    }

    function testClientCanCancelOnlyTheUnreleasedRemainder() public {
        _submit(0);
        vm.prank(CLIENT);
        escrow.approveWork(0);
        uint256 clientBeforeRefund = CLIENT.balance;

        vm.prank(CLIENT);
        escrow.cancelRemaining();

        assertEq(CLIENT.balance, clientBeforeRefund);
        assertEq(escrow.pendingWithdrawals(CLIENT), SECOND);
        assertEq(escrow.pendingWithdrawals(CONTRACTOR), FIRST);
        assertEq(address(escrow).balance, TOTAL);
        assertEq(escrow.releasedAmount(), FIRST);
        assertEq(escrow.refundedAmount(), SECOND);
        assertEq(uint256(_status(0)), uint256(MilestoneEscrow.MilestoneStatus.Released));
        assertEq(uint256(_status(1)), uint256(MilestoneEscrow.MilestoneStatus.Refunded));
    }

    function testCannotCancelWhileCurrentMilestoneIsSubmitted() public {
        _submit(0);
        vm.prank(CLIENT);
        vm.expectRevert(MilestoneEscrow.WrongMilestoneStatus.selector);
        escrow.cancelRemaining();
    }

    function testOnlyClientCanCancel() public {
        _fund(TOTAL);
        vm.prank(CONTRACTOR);
        vm.expectRevert(MilestoneEscrow.NotClient.selector);
        escrow.cancelRemaining();
    }

    function testCancelRevertsWhenAllMilestonesReleased() public {
        _submit(0);
        vm.prank(CLIENT);
        escrow.approveWork(0);
        vm.prank(CONTRACTOR);
        escrow.submitWork(1, keccak256("last"));
        vm.prank(CLIENT);
        escrow.approveWork(1);

        vm.prank(CLIENT);
        vm.expectRevert(MilestoneEscrow.NothingToRefund.selector);
        escrow.cancelRemaining();
    }

    function testRejectingReceiverCannotBlockApprovalAndCanRetryWithdrawal() public {
        RejectingContractor rejecting = new RejectingContractor();
        MilestoneEscrow rejectingEscrow = new MilestoneEscrow(
            CLIENT, payable(address(rejecting)), RESOLVER, REVIEW_PERIOD, _amounts()
        );
        rejecting.setEscrow(rejectingEscrow);
        vm.deal(CLIENT, TOTAL);
        vm.prank(CLIENT);
        rejectingEscrow.fund{value: TOTAL}();
        rejecting.submit(0);
        vm.prank(CLIENT);
        rejectingEscrow.approveWork(0);

        assertEq(rejectingEscrow.pendingWithdrawals(address(rejecting)), FIRST);
        vm.expectRevert(MilestoneEscrow.PaymentFailed.selector);
        rejecting.withdrawAsReceiver();
        assertEq(rejectingEscrow.pendingWithdrawals(address(rejecting)), FIRST);
        assertEq(rejectingEscrow.releasedAmount(), FIRST);
    }

    function testReentrantWithdrawalCannotWithdrawTwice() public {
        ReentrantContractor reentrantContractor = new ReentrantContractor();

        uint128[] memory amounts = _amounts();
        MilestoneEscrow reentrantEscrow = new MilestoneEscrow(
            CLIENT, payable(address(reentrantContractor)), RESOLVER, REVIEW_PERIOD, amounts
        );
        reentrantContractor.setEscrow(reentrantEscrow);

        vm.deal(CLIENT, TOTAL);
        vm.prank(CLIENT);
        reentrantEscrow.fund{value: TOTAL}();

        vm.prank(address(reentrantContractor));
        reentrantEscrow.submitWork(0, keccak256("work"));

        vm.prank(CLIENT);
        reentrantEscrow.approveWork(0);
        assertEq(reentrantEscrow.pendingWithdrawals(address(reentrantContractor)), FIRST);
        reentrantContractor.withdraw();

        assertEq(address(reentrantContractor).balance, FIRST);
        assertEq(reentrantEscrow.pendingWithdrawals(address(reentrantContractor)), 0);
        assertTrue(reentrantContractor.reentryBlocked());
    }

    function testConstructorRejectsInvalidMilestonesAndParties() public {
        uint128[] memory empty = new uint128[](0);
        vm.expectRevert(MilestoneEscrow.EmptyMilestones.selector);
        new MilestoneEscrow(CLIENT, CONTRACTOR, RESOLVER, REVIEW_PERIOD, empty);

        uint128[] memory zeroAmount = new uint128[](1);
        vm.expectRevert(MilestoneEscrow.InvalidMilestoneAmount.selector);
        new MilestoneEscrow(CLIENT, CONTRACTOR, RESOLVER, REVIEW_PERIOD, zeroAmount);

        uint128[] memory validAmounts = _amounts();
        vm.expectRevert(MilestoneEscrow.ZeroAddress.selector);
        new MilestoneEscrow(address(0), CONTRACTOR, RESOLVER, REVIEW_PERIOD, validAmounts);
        vm.expectRevert(MilestoneEscrow.SameParty.selector);
        new MilestoneEscrow(CLIENT, payable(CLIENT), RESOLVER, REVIEW_PERIOD, validAmounts);

        uint128[] memory tooMany = new uint128[](escrow.MAX_MILESTONES() + 1);
        for (uint256 i; i < tooMany.length; ++i) {
            tooMany[i] = 1;
        }
        vm.expectRevert(MilestoneEscrow.TooManyMilestones.selector);
        new MilestoneEscrow(CLIENT, CONTRACTOR, RESOLVER, REVIEW_PERIOD, tooMany);
    }

    function _fund(uint256 amount) private {
        vm.prank(CLIENT);
        escrow.fund{value: amount}();
    }

    function _submit(uint256 milestoneId) private {
        _fund(TOTAL);
        vm.prank(CONTRACTOR);
        escrow.submitWork(milestoneId, keccak256("work"));
    }

    function _status(uint256 milestoneId)
        private
        view
        returns (MilestoneEscrow.MilestoneStatus status)
    {
        (, status,,,) = escrow.milestones(milestoneId);
    }

    function _workHash(uint256 milestoneId) private view returns (bytes32 workHash) {
        (,, workHash,,) = escrow.milestones(milestoneId);
    }

    function _newEscrow() private returns (MilestoneEscrow) {
        return new MilestoneEscrow(CLIENT, CONTRACTOR, RESOLVER, REVIEW_PERIOD, _amounts());
    }

    function _amounts() private pure returns (uint128[] memory amounts) {
        amounts = new uint128[](2);
        amounts[0] = FIRST;
        amounts[1] = SECOND;
    }

    function _status(address escrowAddress, uint256 milestoneId)
        private
        view
        returns (MilestoneEscrow.MilestoneStatus status)
    {
        (, status,,,) = MilestoneEscrow(escrowAddress).milestones(milestoneId);
    }
}

contract ReentrantContractor {
    MilestoneEscrow private escrow;
    bool public reentryBlocked;

    function setEscrow(MilestoneEscrow _escrow) external {
        escrow = _escrow;
    }

    function submit(uint256 milestoneId) external {
        escrow.submitWork(milestoneId, keccak256("work"));
    }

    function withdraw() external {
        escrow.withdraw();
    }

    receive() external payable {
        (bool success,) = address(escrow).call(abi.encodeCall(MilestoneEscrow.withdraw, ()));
        reentryBlocked = !success;
    }
}

contract RejectingContractor {
    MilestoneEscrow private escrow;

    function setEscrow(MilestoneEscrow _escrow) external {
        escrow = _escrow;
    }

    function submit(uint256 milestoneId) external {
        escrow.submitWork(milestoneId, keccak256("work"));
    }

    function withdrawAsReceiver() external {
        escrow.withdraw();
    }

    receive() external payable {
        revert("reject ETH");
    }
}
