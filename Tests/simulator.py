# Loopback simulation only. No Bonjour advertisement, no persistent home.
import asyncio, tempfile, os
from pyhap.accessory_driver import AccessoryDriver
from pyhap.accessory import Accessory
async def run():
    with tempfile.TemporaryDirectory() as d:
        driver = AccessoryDriver(address="127.0.0.1",listen_address="127.0.0.1",port=51836,
            persist_file=os.path.join(d,'test'),pincode=b'123-45-678',loop=asyncio.get_running_loop())
        a=Accessory(driver,'Study')
        s=a.add_preload_service('Thermostat',chars=['CurrentRelativeHumidity'])
        for k,v in [('CurrentHeatingCoolingState',1),('CurrentTemperature',20.5),('CurrentRelativeHumidity',51),('TargetTemperature',20),('TargetHeatingCoolingState',1)]:
            s.get_characteristic(k).set_value(v)
        driver.add_accessory(accessory=a)
        driver.async_update_advertisement=lambda:None
        await driver.http_server.async_start(asyncio.get_running_loop())
        print('ready',flush=True)
        await asyncio.sleep(600)
asyncio.run(run())
