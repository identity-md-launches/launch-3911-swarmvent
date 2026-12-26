// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

/// @dev The few Foundry cheatcodes these suites use. The project vendors no forge-std and the
///      verifier has no network, so they are declared here instead of vendoring the whole library.
interface MiniVm {
    struct Log {
        bytes32[] topics;
        bytes data;
        address emitter;
    }

    function assertTrue(bool condition, string calldata error) external pure;
    function assertFalse(bool condition, string calldata error) external pure;
    function assertEq(uint256 left, uint256 right, string calldata error) external pure;
    function assertEq(address left, address right, string calldata error) external pure;
    function assertEq(bytes32 left, bytes32 right, string calldata error) external pure;
    function assertEq(bytes calldata left, bytes calldata right, string calldata error) external pure;
    function deal(address account, uint256 balance) external;
    function expectRevert() external;
    function getRecordedLogs() external returns (Log[] memory logs);
    function prank(address sender) external;
    function prank(address sender, address origin) external;
    function recordLogs() external;
    function revertToState(uint256 id) external returns (bool success);
    function revertToStateAndDelete(uint256 id) external returns (bool success);
    function snapshotState() external returns (uint256 id);
}

/// @dev The part of forge-std's `Test` these suites use, under the same names.
abstract contract Test {
    MiniVm internal constant vm = MiniVm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function assertTrue(bool condition, string memory error) internal pure {
        vm.assertTrue(condition, error);
    }

    function assertFalse(bool condition, string memory error) internal pure {
        vm.assertFalse(condition, error);
    }

    function assertEq(uint256 left, uint256 right, string memory error) internal pure {
        vm.assertEq(left, right, error);
    }

    function assertEq(address left, address right, string memory error) internal pure {
        vm.assertEq(left, right, error);
    }

    function assertEq(bytes32 left, bytes32 right, string memory error) internal pure {
        vm.assertEq(left, right, error);
    }

    function assertEq(bytes memory left, bytes memory right, string memory error) internal pure {
        vm.assertEq(left, right, error);
    }

    /// @dev Keeps `x` when it is already in range, otherwise wraps it into `[min, max]`.
    function bound(uint256 x, uint256 min, uint256 max) internal pure returns (uint256) {
        require(min <= max, "bound: empty range");
        if (x >= min && x <= max) return x;
        // `x` is out of range, so the range is not the whole of uint256 and its size fits.
        return min + x % (max - min + 1);
    }
}
