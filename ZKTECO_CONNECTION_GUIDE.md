# Connecting a ZKTeco biometric device (updated 2026-12-01)

There is one way to connect: **the branch PC reads the device over the network on port 4370.**
The device does not push to the PC, and the old "Cloud Server / ADMS on port 8088" set-up is no
longer used. The same steps are inside the app under **Biometric devices → Setup guide**.

## How it works
- One PC per branch reads the devices: the branch server PC (automatic), or the PC an admin
  chooses on **Biometric devices → Sync**.
- On that PC the GMWF reader (Python + pyzk, installed with GMWF) reads each device every
  2 minutes, sets the device clock when it is more than 2 minutes off, and hands new punches to
  the app. The app records them and uploads them to the cloud.
- Punches are never cleared from the device.
- The reader's files are in `%APPDATA%\GMWF\biometric` (device list, status, punch files).

## Steps
1. **Network.** Connect the device with a cable to the same router or switch as the branch
   server PC.
2. **Fixed IP.** On the device go to **M/OK → Comm. → Ethernet**:
   - IP: a free address on the PC's network, e.g. `192.168.1.201`;
   - mask `255.255.255.0`, gateway = the router (e.g. `192.168.1.1`);
   - DHCP **off**.
3. **Connection.** On the device go to **M/OK → Comm. → PC Connection**:
   - port `4370`;
   - Comm Key `0`, or enter the same number in the app.
4. **Reader PC.** In the app open **Biometric devices**:
   - **Engine** must show Python and the device library as installed;
   - **Sync** must say this PC reads the branch devices.
5. **Add the device.** Use **Biometric devices → Add device**:
   - **Find:** search the network and pick its IP;
   - **Test:** the app shows the model, serial and clock;
   - **Place:** choose the branch, the camp (if the branch has camps), what the device is used for, and a name.

   The same device (same serial number) can only be added once.
6. **PINs.**
   - In **Biometric devices → PINs**, give everyone a PIN.
   - On the device go to **User Mgt → New User**, set User ID = their PIN, then **Enroll FP**.
7. **Check.**
   - Punch once.
   - Within 2 minutes it shows on the **Punches** tab, and the device shows **Online**.

## When it says "No reply"
- Check the device is on and the cable is in.
- Check the IP on the device matches the app.
- Check the PC and the device are on the same network (`192.168.1.x` with `192.168.1.x`).
- Open **Engine** and read the last result for that device.

## Rules
- One device = one record (same serial number, or same IP in the same branch).
- Devices are never deleted. They are **retired** with a reason, and can be brought back.
- Only Admin / HQ can add, edit or retire devices, or choose the reader PC.
- Names always show as branch and camp (e.g. "Karachi · Saddar Dispensary"), never raw ids.
