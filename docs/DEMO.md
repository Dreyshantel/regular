# Demo video script (about 3 minutes)

Record the browser on gnoweb (`https://onyx.testnets.gno.land`) with two wallet accounts ready: **Bard** (creator) and **Fan**. Run `./scripts/demo.sh` first if you want the pages pre-filled, or do steps 2 to 4 live.

Replace `<D>` with the deployer address and `<C>` with the creator address.

## 0:00 – The problem (20 s)
> "Creators on gno.land have no way to get recurring support, and dApps have no way to know who someone's supporters are. Regulars fixes both: memberships that pay creators by the second, and a one-line membership check any realm can import."

Show the Regulars home page: `/r/<D>/regulars`.

## 0:20 – A creator opens a page (30 s)
- As **Bard**, call `Register` from the help page (`$help&func=Register`).
- Call `AddTier("Regular", "...", 1000000, "10m")` and `AddTier("Patron", "...", 3000000, "10m")`.
- Open `/r/<D>/regulars:c/<C>`: two tiers with Join links.
> "Ten-minute periods are just for the demo. Real tiers would be 30 days."

## 0:50 – A fan joins (30 s)
- As **Fan**, click **Join Regular** and send 3 GNOT (three periods).
- Show the creator page: one member, paid until 30 minutes from now.
- Show `/r/<D>/regulars:m/<fan>`: membership, refundable amount, renew and cancel links.

## 1:20 – Money streams by the second (25 s)
- Refresh the creator page twice a few seconds apart: **"GNOT ready"** climbs.
- As **Bard**, click **claim**. Show the wallet balance going up.
> "No monthly pull from anyone's wallet. The fan prepaid, and the creator earns it second by second."

## 1:45 – Any realm can gate on it: the Backroom (40 s)
- Open `/r/<D>/backroom:<C>`.
- As **Fan**, `Say` a message: it appears.
- As a third account with no membership, try `Say`: it is refused with "members only".
- Show the code on GitHub, `realm/backroom/backroom.gno`:
  ```go
  if caller != creator && !regulars.IsMember(creator, caller) {
      panic(ErrNotRegular)
  }
  ```
> "That's the whole integration. Boards, blogs, games and DAOs can do the same."

## 2:25 – Fair exit (20 s)
- As **Fan**, click **cancel** on the member page. The unstreamed GNOT comes straight back.
- Try `Say` again in the Backroom: refused. The door closed on the very next call.

## 2:45 – Close (15 s)
- Flash the test run (`gno test ./... -v`) and the README.
> "Regulars: memberships for gno.land, and a building block for every realm. Tested down to the last ugnot. Thanks!"
