// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ERC20Mock} from "@openzeppelin/contracts/mocks/token/ERC20Mock.sol";
import {ERC4626Mock} from "@openzeppelin/contracts/mocks/token/ERC4626Mock.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";
import {SnapMidas} from "../target/packages/redstone-oev/snap/SnapMidas.sol";
import {Asset} from "../target/packages/redstone-oev/snap/SettleNativeAtomicProviderStorageV1.sol";

contract SnapCaller {
    function pause(SnapMidas snap) external { snap.pause(); }
    function unpause(SnapMidas snap) external { snap.unpause(); }
}

contract MockPriceFeed {
    int256 public answer = 1e18;
    uint8 public decimals = 18;
    function setAnswer(int256 nextAnswer) external { answer = nextAnswer; }
    function latestRoundData() external view returns (uint80, int256, uint256, uint256, uint80) {
        return (1, answer, block.timestamp, block.timestamp, 1);
    }
}

contract SnapBaselineTest {
    uint256 constant UNIT = 1e18;

    function _deploy() internal returns (SnapMidas snap, SnapMidas implementation) {
        ERC20Mock stable = new ERC20Mock();
        ERC4626Mock vault = new ERC4626Mock(address(stable));
        implementation = new SnapMidas(vault, address(this), address(0));
        ERC1967Proxy proxy = new ERC1967Proxy(
            address(implementation), abi.encodeWithSignature("initialize(address)", address(this))
        );
        snap = SnapMidas(address(proxy));
    }

    function _market(uint256 maxExposure)
        internal
        returns (SnapMidas snap, ERC20Mock stable, ERC20Mock rwa, ERC4626Mock vault)
    {
        stable = new ERC20Mock();
        rwa = new ERC20Mock();
        vault = new ERC4626Mock(address(stable));
        SnapMidas implementation = new SnapMidas(vault, address(this), address(0));
        ERC1967Proxy proxy = new ERC1967Proxy(
            address(implementation), abi.encodeWithSignature("initialize(address)", address(this))
        );
        snap = SnapMidas(address(proxy));

        MockPriceFeed feed = new MockPriceFeed();
        snap.setDepegCheckDisabled(true);
        snap.setAsset(address(rwa), address(feed), 0, 3600, maxExposure, UNIT);

        stable.mint(address(this), 1_000 * UNIT);
        stable.approve(address(vault), type(uint256).max);
        vault.deposit(1_000 * UNIT, address(snap));
    }

    function testImplementationInitializerIsLocked() external {
        (SnapMidas snap, SnapMidas implementation) = _deploy();
        snap;
        (bool ok,) = address(implementation).call(
            abi.encodeWithSignature("initialize(address)", address(this))
        );
        require(!ok, "implementation initializer unexpectedly available");
    }

    function testProxyInitializesOnceAndOwnerControlsPause() external {
        (SnapMidas snap,) = _deploy();
        require(snap.owner() == address(this), "proxy owner mismatch");

        (bool secondInit,) = address(snap).call(
            abi.encodeWithSignature("initialize(address)", address(0xBEEF))
        );
        require(!secondInit, "proxy initialized twice");

        SnapCaller caller = new SnapCaller();
        (bool unauthorized,) = address(caller).call(
            abi.encodeWithSignature("pause(address)", address(snap))
        );
        require(!unauthorized, "non-owner paused contract");

        snap.pause();
        require(snap.paused(), "pause did not persist");
        (bool unauthorizedUnpause,) = address(caller).call(
            abi.encodeWithSignature("unpause(address)", address(snap))
        );
        require(!unauthorizedUnpause, "non-owner unpaused contract");
        snap.unpause();
        require(!snap.paused(), "owner could not unpause");
    }

    function testSellEnforcesMinOutAndLeavesAccountingUnchangedOnRevert() external {
        (SnapMidas snap, , ERC20Mock rwa, ) = _market(100 * UNIT);
        rwa.mint(address(this), 10 * UNIT);
        rwa.approve(address(snap), type(uint256).max);

        (bool ok,) = address(snap).call(
            abi.encodeWithSignature("sell(address,uint256,uint256)", address(rwa), 10 * UNIT, 10 * UNIT + 1)
        );
        require(!ok, "sell bypassed minOut");
        require(snap.accounted(address(rwa)) == 0, "accounting changed after reverted sell");
        Asset memory asset = snap.assets(address(rwa));
        require(asset.exposure == 0, "exposure changed after reverted sell");
    }

    function testSellEnforcesMaxExposure() external {
        (SnapMidas snap, , ERC20Mock rwa, ) = _market(5 * UNIT);
        rwa.mint(address(this), 6 * UNIT);
        rwa.approve(address(snap), type(uint256).max);

        (bool ok,) = address(snap).call(
            abi.encodeWithSignature("sell(address,uint256,uint256)", address(rwa), 6 * UNIT, 0)
        );
        require(!ok, "sell bypassed maxExposure");
        require(snap.accounted(address(rwa)) == 0, "accounting changed after cap rejection");
    }

    function testSuccessfulSellUpdatesAccountingAndPaysStable() external {
        (SnapMidas snap, ERC20Mock stable, ERC20Mock rwa, ) = _market(100 * UNIT);
        rwa.mint(address(this), 10 * UNIT);
        rwa.approve(address(snap), type(uint256).max);
        uint256 beforeStable = stable.balanceOf(address(this));

        uint256 out = snap.sell(address(rwa), 10 * UNIT, 10 * UNIT);
        require(out == 10 * UNIT, "unexpected quote output");
        require(stable.balanceOf(address(this)) == beforeStable + out, "stable payout mismatch");
        require(snap.accounted(address(rwa)) == 10 * UNIT, "accounted mismatch");
        Asset memory asset = snap.assets(address(rwa));
        require(asset.exposure == 10 * UNIT, "exposure mismatch");
    }
}


interface IMidasMockToken { function transferFrom(address from, address to, uint256 amount) external returns (bool); }

contract MockMidasRedemptionVault {
    struct Request { address sender; address tokenOut; uint8 status; uint256 amount; }
    mapping(uint256 => Request) public requests;
    uint256 public nextId = 1;
    address public rwaToken;

    function setRwaToken(address token) external { rwaToken = token; }

    function redeemRequest(address tokenOut, uint256 amount) external returns (uint256 requestId) {
        IMidasMockToken(rwaToken).transferFrom(msg.sender, address(this), amount);
        requestId = nextId++;
        requests[requestId] = Request(msg.sender, tokenOut, 0, amount);
    }

    function redeemRequests(uint256 requestId)
        external view returns (address sender, address tokenOut, uint8 status, uint256 amountMToken, uint256 mTokenRate, uint256 tokenOutRate)
    {
        Request memory r = requests[requestId];
        return (r.sender, r.tokenOut, r.status, r.amount, 1, 1);
    }

    function setStatus(uint256 requestId, uint8 status) external { requests[requestId].status = status; }

}

contract SnapMidasLifecycleTest {
    uint256 constant UNIT = 1e18;

    function _market(uint256 maxExposure)
        internal
        returns (SnapMidas snap, ERC20Mock stable, ERC20Mock rwa, ERC4626Mock vault)
    {
        stable = new ERC20Mock();
        rwa = new ERC20Mock();
        vault = new ERC4626Mock(address(stable));
        SnapMidas implementation = new SnapMidas(vault, address(this), address(0));
        ERC1967Proxy proxy = new ERC1967Proxy(
            address(implementation), abi.encodeWithSignature("initialize(address)", address(this))
        );
        snap = SnapMidas(address(proxy));
        MockPriceFeed feed = new MockPriceFeed();
        snap.setDepegCheckDisabled(true);
        snap.setAsset(address(rwa), address(feed), 0, 3600, maxExposure, UNIT);
        stable.mint(address(this), 1_000 * UNIT);
        stable.approve(address(vault), type(uint256).max);
        vault.deposit(1_000 * UNIT, address(snap));
    }

    function testMidasProcessedRequestBooksAndLowersExposure() external {
        (SnapMidas snap, ERC20Mock stable, ERC20Mock rwa, ERC4626Mock vault) = _market(100 * UNIT);
        MockMidasRedemptionVault midas = new MockMidasRedemptionVault();
        midas.setRwaToken(address(rwa));
        snap.setMidasVault(address(rwa), address(midas));
        rwa.mint(address(this), 10 * UNIT);
        rwa.approve(address(snap), type(uint256).max);
        snap.sell(address(rwa), 10 * UNIT, 10 * UNIT);
        uint256 requestId = snap.redeemAtMidas(address(rwa), 10 * UNIT);
        require(snap.accounted(address(rwa)) == 0, "accounted not reduced on filing");
        require(snap.filed(address(rwa), address(midas), requestId) == 10 * UNIT, "filed mismatch");
        midas.setStatus(requestId, 1);
        stable.mint(address(snap), 10 * UNIT);
        snap.bookMidasRedemption(address(rwa), address(midas), requestId);
        require(snap.filed(address(rwa), address(midas), requestId) == 0, "filed not cleared");
        require(snap.accounted(address(rwa)) == 0, "accounted changed unexpectedly");
        Asset memory asset = snap.assets(address(rwa));
        require(asset.exposure == 0, "exposure not lowered");
        require(stable.balanceOf(address(vault)) == 1_000 * UNIT, "stable proceeds not deposited");
    }

    function testMidasCanceledRequestSupportsBoundedPartialReturns() external {
        (SnapMidas snap, , ERC20Mock rwa, ) = _market(100 * UNIT);
        MockMidasRedemptionVault midas = new MockMidasRedemptionVault();
        midas.setRwaToken(address(rwa));
        snap.setMidasVault(address(rwa), address(midas));
        rwa.mint(address(this), 10 * UNIT);
        rwa.approve(address(snap), type(uint256).max);
        snap.sell(address(rwa), 10 * UNIT, 10 * UNIT);
        uint256 requestId = snap.redeemAtMidas(address(rwa), 10 * UNIT);
        midas.setStatus(requestId, 2);
        rwa.mint(address(snap), 4 * UNIT);
        snap.accountReturned(address(rwa), address(midas), requestId, 4 * UNIT);
        require(snap.filed(address(rwa), address(midas), requestId) == 6 * UNIT, "partial filed mismatch");
        require(snap.accounted(address(rwa)) == 4 * UNIT, "partial return not accounted");
        rwa.mint(address(snap), 6 * UNIT);
        (bool excessive,) = address(snap).call(
            abi.encodeWithSignature("accountReturned(address,address,uint256,uint256)", address(rwa), address(midas), requestId, 7 * UNIT)
        );
        require(!excessive, "return exceeded remaining filed amount");
        snap.accountReturned(address(rwa), address(midas), requestId, 6 * UNIT);
        require(snap.filed(address(rwa), address(midas), requestId) == 0, "filed not exhausted");
        require(snap.accounted(address(rwa)) == 10 * UNIT, "full return accounting mismatch");
        Asset memory asset = snap.assets(address(rwa));
        require(asset.exposure == 10 * UNIT, "returned RWA exposure should remain");
    }

    function testMidasWriteOffOnlyRemovesUnreturnedRemainder() external {
        (SnapMidas snap, , ERC20Mock rwa, ) = _market(100 * UNIT);
        MockMidasRedemptionVault midas = new MockMidasRedemptionVault();
        midas.setRwaToken(address(rwa));
        snap.setMidasVault(address(rwa), address(midas));
        rwa.mint(address(this), 10 * UNIT);
        rwa.approve(address(snap), type(uint256).max);
        snap.sell(address(rwa), 10 * UNIT, 10 * UNIT);
        uint256 requestId = snap.redeemAtMidas(address(rwa), 10 * UNIT);
        midas.setStatus(requestId, 2);
        rwa.mint(address(snap), 4 * UNIT);
        snap.accountReturned(address(rwa), address(midas), requestId, 4 * UNIT);
        snap.writeOff(address(rwa), address(midas), requestId);
        require(snap.filed(address(rwa), address(midas), requestId) == 0, "writeoff did not clear remainder");
        require(snap.accounted(address(rwa)) == 4 * UNIT, "writeoff altered returned accounting");
        Asset memory asset = snap.assets(address(rwa));
        require(asset.exposure == 4 * UNIT, "writeoff exposure mismatch");
    }

}


import {SnapOpenEden} from "../target/packages/redstone-oev/snap/SnapOpenEden.sol";

contract MockOpenEdenVault is ERC20Mock {
    mapping(address => uint256) public pending;

    function redeem(uint256 shares, address receiver) external {
        _burn(msg.sender, shares);
        pending[receiver] += shares;
    }

    function getWithdrawalUserInfo(address user) external view returns (uint256 shares) {
        return pending[user];
    }

    function setPending(address user, uint256 shares) external {
        pending[user] = shares;
    }

    function returnRwa(address receiver, uint256 amount) external {
        _mint(receiver, amount);
    }
}

contract OpenEdenCaller {
    function lower(SnapOpenEden snap, address rwa, uint256 amount) external {
        snap.lowerQueued(rwa, amount);
    }
}

contract SnapOpenEdenLifecycleTest {
    uint256 constant UNIT = 1e18;

    function _market(uint256 maxExposure)
        internal
        returns (SnapOpenEden snap, ERC20Mock stable, MockOpenEdenVault rwa, ERC4626Mock vault)
    {
        stable = new ERC20Mock();
        rwa = new MockOpenEdenVault();
        vault = new ERC4626Mock(address(stable));
        SnapOpenEden implementation = new SnapOpenEden(vault, address(this), address(0));
        ERC1967Proxy proxy = new ERC1967Proxy(
            address(implementation), abi.encodeWithSignature("initialize(address)", address(this))
        );
        snap = SnapOpenEden(address(proxy));

        MockPriceFeed feed = new MockPriceFeed();
        snap.setDepegCheckDisabled(true);
        snap.setAsset(address(rwa), address(feed), 0, 3600, maxExposure, UNIT);
        snap.setMinRedeem(address(rwa), UNIT);

        stable.mint(address(this), 1_000 * UNIT);
        stable.approve(address(vault), type(uint256).max);
        vault.deposit(1_000 * UNIT, address(snap));
    }

    function _sellAndQueue(SnapOpenEden snap, MockOpenEdenVault rwa, uint256 amount) internal {
        rwa.mint(address(this), amount);
        rwa.approve(address(snap), type(uint256).max);
        snap.sell(address(rwa), amount, amount);
        snap.redeemAtOpenEden(address(rwa), amount);
    }

    function testOpenEdenQueueRequiresProcessedOrReturnedAmount() external {
        (SnapOpenEden snap,, MockOpenEdenVault rwa,) = _market(100 * UNIT);
        _sellAndQueue(snap, rwa, 10 * UNIT);

        require(snap.queued(address(rwa)) == 10 * UNIT, "queued mismatch");
        require(snap.accounted(address(rwa)) == 0, "accounted not reduced");
        Asset memory asset = snap.assets(address(rwa));
        require(asset.exposure == 10 * UNIT, "exposure changed before settlement");

        (bool ok,) = address(snap).call(
            abi.encodeWithSignature("bookOpenEdenRedemption(address)", address(rwa))
        );
        require(!ok, "unprocessed redemption was booked");
        require(snap.queued(address(rwa)) == 10 * UNIT, "queue changed after revert");
        require(snap.accounted(address(rwa)) == 0, "accounting changed after revert");
    }

    function testOpenEdenBooksPartialReturnAndProcessedRemainder() external {
        (SnapOpenEden snap,, MockOpenEdenVault rwa,) = _market(100 * UNIT);
        _sellAndQueue(snap, rwa, 10 * UNIT);

        // OpenEden has processed 6 units; 4 remain pending and 2 RWA units returned.
        rwa.setPending(address(snap), 4 * UNIT);
        rwa.returnRwa(address(snap), 2 * UNIT);
        snap.bookOpenEdenRedemption(address(rwa));

        require(snap.queued(address(rwa)) == 4 * UNIT, "remaining queue mismatch");
        require(snap.accounted(address(rwa)) == 2 * UNIT, "returned RWA not accounted");
        Asset memory asset = snap.assets(address(rwa));
        require(asset.exposure == 6 * UNIT, "processed exposure mismatch");
    }

    function testOpenEdenFullyProcessedRequestClearsQueueAndExposure() external {
        (SnapOpenEden snap,, MockOpenEdenVault rwa,) = _market(100 * UNIT);
        _sellAndQueue(snap, rwa, 10 * UNIT);

        rwa.setPending(address(snap), 0);
        snap.bookOpenEdenRedemption(address(rwa));

        require(snap.queued(address(rwa)) == 0, "completed queue not cleared");
        require(snap.accounted(address(rwa)) == 0, "unexpected returned RWA");
        Asset memory asset = snap.assets(address(rwa));
        require(asset.exposure == 0, "processed exposure not reduced");
    }

    function testOpenEdenReturnedRwaIsAccountedAndExposureRetained() external {
        (SnapOpenEden snap,, MockOpenEdenVault rwa,) = _market(100 * UNIT);
        _sellAndQueue(snap, rwa, 10 * UNIT);

        // Simulate cancellation/return of the full amount: all shares are back, none pending.
        rwa.setPending(address(snap), 0);
        rwa.returnRwa(address(snap), 10 * UNIT);
        snap.bookOpenEdenRedemption(address(rwa));

        require(snap.queued(address(rwa)) == 0, "returned queue not cleared");
        require(snap.accounted(address(rwa)) == 10 * UNIT, "returned amount not accounted");
        Asset memory asset = snap.assets(address(rwa));
        require(asset.exposure == 10 * UNIT, "returned exposure should remain");
    }

    function testOpenEdenMultipleQueuedRedemptionsSettleIndependently() external {
        (SnapOpenEden snap,, MockOpenEdenVault rwa,) = _market(100 * UNIT);
        _sellAndQueue(snap, rwa, 10 * UNIT);
        _sellAndQueue(snap, rwa, 5 * UNIT);

        require(snap.queued(address(rwa)) == 15 * UNIT, "combined queue mismatch");
        require(snap.accounted(address(rwa)) == 0, "combined accounted mismatch");

        // First request is processed; the second remains pending.
        rwa.setPending(address(snap), 5 * UNIT);
        snap.bookOpenEdenRedemption(address(rwa));
        require(snap.queued(address(rwa)) == 5 * UNIT, "second request queue lost");
        require(snap.accounted(address(rwa)) == 0, "unexpected return accounting");
        Asset memory afterFirst = snap.assets(address(rwa));
        require(afterFirst.exposure == 5 * UNIT, "processed exposure not isolated");

        // The remaining request is cancelled and all its RWA is returned.
        rwa.setPending(address(snap), 0);
        rwa.returnRwa(address(snap), 5 * UNIT);
        snap.bookOpenEdenRedemption(address(rwa));
        require(snap.queued(address(rwa)) == 0, "final queue not cleared");
        require(snap.accounted(address(rwa)) == 5 * UNIT, "returned second request not accounted");
        Asset memory afterSecond = snap.assets(address(rwa));
        require(afterSecond.exposure == 5 * UNIT, "returned exposure was incorrectly reduced");
    }

    function testOpenEdenOnlyOwnerCanLowerQueuedAmount() external {
        (SnapOpenEden snap,, MockOpenEdenVault rwa,) = _market(100 * UNIT);
        _sellAndQueue(snap, rwa, 10 * UNIT);

        OpenEdenCaller caller = new OpenEdenCaller();
        (bool unauthorized,) = address(caller).call(
            abi.encodeWithSignature("lower(address,address,uint256)", address(snap), address(rwa), UNIT)
        );
        require(!unauthorized, "non-owner lowered queued amount");
        require(snap.queued(address(rwa)) == 10 * UNIT, "unauthorized call changed queue");
    }
}
