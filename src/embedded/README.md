# Project-Incubadora Software

## Notes before you start :raised_back_of_hand:

 add the current user to the dialout group. This will allow us to use the USB directly

```bash
sudo usermod -a -G dialout $USER
```
We also add ourselves to the group temporarily so we don't have to log in to the system again. If we do not, it will be necessary to restart for the changes to take effect.

```bash
newgrp dialout
```

if you are usign ubuntu 22 and the esp32cam motherboard based on "ID 1a86:7523 QinHeng Electronics CH340 serial converter" you won't be able to use the device. This happens because of conflict between product IDs (a Braille screen reader and my CH340 based chip). Here is the solution :

Edit /usr/lib/udev/rules.d/85-brltty.rules; Search for this line and comment it out:

```bash
ENV{PRODUCT}=="1a86/7523/*", ENV{BRLTTY_BRAILLE_DRIVER}="bm", GOTO="brltty_usb_run"
```

then reboot.


## Firmware with lua support

 clone the repository

```bash
git clone --branch dev-esp32 --depth=1 --shallow-submodules --recurse-submodules https://github.com/nodemcu/nodemcu-firmware.git firmwareESP32 
```
 Once cloned enter the downloaded file with:

```bash
 cd firmwareESP32
```
then download the sdkmanager file to be able to compile the firmware:

```bash
 wget -c https://cutt.ly/QwjY9Sdt --output-document sdkconfig --show-progress
```
```bash
git pull
```
```bash
./install.sh
```
```bash
make menuconfig  
```

```bash
make -j4  
```


## Burn Firmware with ESPTool

__Installation of ESPTool__

```bash
sudo apt install esptool
```


Put the ESP32 in programming mode by holding the IO0 button and pressing the RST button at the same time.

from the 'build' folder run:

```bash
esptool --chip esp32 --port /dev/ttyUSB0 --baud 921600 --before default_reset --after hard_reset write_flash -z --flash_mode dio --flash_freq 80m --flash_size detect 0x1000 bootloader/bootloader.bin 0x10000 NodeMCU.bin 0x8000 partitions.bin
```
or
```bash
make flash
```

## Load the Lua scripts

To load the scripts we have 2 options:
* [EspLorer](https://github.com/4refr0nt/ESPlorer)
* [nodemcu-uploader](https://pypi.org/project/nodemcu-uploader/)

## Editing Lua scripts
* [ZeroBrane](https://studio.zerobrane.com/)
* VSCodium... remember to install sumneko's Lua package, then using the open addon manager install esp32 definitions. 


## Option 1 (ESPlorer, must be latest version)
* [Link to git and readme for the latest version of ESPlorer](https://github.com/4refr0nt/ESPlorer)

 clone the repository:

```bash
git clone https://github.com/4refr0nt/ESPlorer.git
```
after cloning it:

```bash
cd ESPlorer
./mvnw clean package
```
to execute ESPlorer:

```bash
java -jar target/ESPlorer.jar
```

## Option 2 (nodemcu-uploader)

installation:

```bash
sudo pip install nodemcu-uploader
```
once installed, we can upload files using:

```bash
nodemcu-uploader upload init.lua
```

to see the different commands that can be used:
```bash
nodemcu-uploader -h
```

## Option 3 (ZeroBraneStudio)

installation:
```bash
wget https://download.zerobrane.com/ZeroBraneStudioEduPack-1.90-linux.sh
```
After downloading, we give it execution permission with:

```bash
chmod +x ZeroBraneStudioEduPack-1.90-linux.sh
```
after giving it permissions, run the installer:

```bash
./ZeroBraneStudioEduPack-1.90-linux.sh
```

## Useful Links

* [Pad incubadora](https://pad.codigosur.org/AM_Proyecto_Incubadora)
* [Sensor information BME280](https://3iinc.xyz/blog/how-to-use-i2c-sensor-bme280-with-esp32cam/)
* [Documentation nodemcu](https://nodemcu.readthedocs.io/en/dev-esp32)
* [Repository with modules Lua](https://github.com/novalabsxyz/api-examples/blob/master/script/bme280/bme280.lua)
* [Sensor information DHT22](https://nodemcu.readthedocs.io/en/dev-esp32/modules/dht/#dhtread2x)
* [Git Tutorials](https://rogerdudler.github.io/git-guide/index.es.html )
* [Files and photos](https://nube.altermundi.net/s/3arPqaHxs763pmB?path=%2F)


## Files on the ESP32

The board keeps two copies of the firmware, `A/` and `B/`, so it can try a new version and go back to
the previous one if it fails (see [doc/actualizacion-remota.md](doc/actualizacion-remota.md)).
`boot.json` says which copy is active.

| On the board | From | Notes |
|---|---|---|
| `init.lua` | `boot/` | stable boot: picks the copy and supervises a new one under test; not updated remotely |
| `arranque.lua` | `boot/` | logic of `init.lua` |
| `credentials.lua` | `libs/` | pins and humidifier polarity of that board; runs first and leaves the outputs in a safe state; never overwritten |
| `A/main.lua` | `app/` | entry point of the firmware |
| `A/incubatorController.lua` | `app/` | |
| `A/incubator.lua` | `app/` | |
| `A/configurator.lua` | `app/` | |
| `A/restapi.lua` | `app/` | |
| `A/wifiinit.lua` | `app/` | |
| `A/SendToGrafana.lua` | `app/` | |
| `A/bme280.lua` | `libs/` | |
| `A/deque.lua` | `libs/` | |
| `A/log.lua` | `libs/` | |
| `A/version.json` | generated | version installed in that copy |

`credentials.lua` holds the pinout and the humidifier polarity (`HUMID_ON`/`HUMID_OFF`: H-bridge, active high, `1`/`0`, which is the default when they are missing; relay active low `0`/`1`). It depends on the hardware of each board: the copy in the repo is only the template for new boards. WiFi is configured through the API and saved in `config.json` on the board, which must not be overwritten. To check the list against the code, run `tools/subir_placa.py --lista`: it follows `require`/`dofile` from `app/main.lua`.

## Upload the files with `tools/subir_placa.py`

Step-by-step guide in Spanish, including safe testing of a new firmware and remote updates:
[doc/guia-subir-y-actualizar.md](doc/guia-subir-y-actualizar.md).

1. Install pyserial (once): `sudo apt install python3-serial`. Your user must be in the `dialout` group (see the notes at the top).
2. Check out the branch with the firmware you want: the script uploads the files of the current checkout.
3. Connect the board by USB and find its port with `ls /dev/ttyUSB*`. Close ESPlorer or any serial monitor that is using it.
4. From `src/embedded`, run:

   ```bash
   tools/subir_placa.py --puerto /dev/ttyUSB0
   ```

   The script:
   - backs up every file on the board to `respaldos/<mac>-<date>/` (`--sin-respaldo` skips it; the folder is ignored by git);
   - stops the app by renaming `init.lua` to `init_off.lua` and restarting the board;
   - never overwrites `credentials.lua`: it uploads the template only if the board has none, and otherwise prints the differences with the repo; then it runs it, so the outputs stay in a safe state;
   - uploads the firmware to the active copy (`A/` on a new board) and checks each file with a checksum; files that are already identical are skipped, and files in that copy that are no longer part of the firmware are removed;
   - removes from the root the firmware files of the old layout (before `A/` and `B/`);
   - writes `boot.json` with that copy active and no pending test: an upload by cable is not tested;
   - with `--prueba`, it uploads to the other copy instead and starts it under test: if it does not reach the checkpoint, the board goes back to the previous copy by itself;
   - uploads `init.lua` last, restarts the board and looks for Lua errors in the boot log.
5. It must end with `Arranque: OK`. Errors about the BME280 sensor or Grafana are expected on a bench board without a sensor or WiFi.

If the upload is interrupted, the board stays without `init.lua` and does not start the app: run the script again. To go back to a previous version, check out that version and run the script again, or upload the files from the backup folder with ESPlorer, leaving `init.lua` for last.

### Uploading by hand (ESPlorer)

Upload `arranque.lua` (and `credentials.lua`, only on a new board) to the root, the firmware files to `A/` (for example `A/incubator.lua`), and `boot/init.lua` last. Do not upload `config.json`.



