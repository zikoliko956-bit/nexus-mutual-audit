// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface ISnapMainnetView {
    function owner() external view returns (address);
    function paused() external view returns (bool);
    function vaultLiquidity() external view returns (uint256);
}

contract SnapMainnetForkSmokeTest {
    address constant SNAP_MIDAS = 0xdEEF55CD91aDb852fC6F7eb50a2411696Fd292Fe;
    address constant SNAP_OPENEDEN = 0x4e8e43608e0a07BC8335f768a02571314F76a734;

    function _checkProxy(address target) internal view {
        require(target.code.length > 0, "proxy has no code on fork");
        ISnapMainnetView snap = ISnapMainnetView(target);
        require(snap.owner() != address(0), "proxy owner is zero");
        // Read-only checks: no state changes or transactions are sent to mainnet.
        snap.paused();
        snap.vaultLiquidity();
    }

    function testSnapMidasMainnetProxyReadOnlySmoke() external view {
        _checkProxy(SNAP_MIDAS);
    }

    function testSnapOpenEdenMainnetProxyReadOnlySmoke() external view {
        _checkProxy(SNAP_OPENEDEN);
    }
}
