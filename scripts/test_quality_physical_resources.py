import unittest
from physical_android_resources import parse_battery,metrics

class PhysicalResourceTests(unittest.TestCase):
    def test_reject_charging_and_invalid_counter(self):
        valid="AC powered: false\nUSB powered: false\nWireless powered: false\nCharge counter: 3000000\nvoltage: 3900\ntemperature: 280\nlevel: 80"
        self.assertEqual(parse_battery(valid)["charge_uah"],3000000)
        for bad in (valid.replace("USB powered: false","USB powered: true"),valid.replace("3000000","0")):
            with self.assertRaises(ValueError): parse_battery(bad)

    def test_energy_integral_and_missing_duration(self):
        def sample(t,c): return {"elapsed_s":t,"battery":{"charge_uah":c,"voltage_mv":4000,"temperature_tenths_c":280},"pss_kib":100000,"cpu_percent":1.0}
        rows=[sample(0,3000000),sample(1800,2900000)]
        result=metrics(rows)
        self.assertEqual(result["device_discharge_mwh"],400)
        self.assertEqual(result["device_average_mw"],800)
        with self.assertRaises(ValueError): metrics([sample(0,3000000),sample(30,2990000)])
        with self.assertRaises(ValueError): metrics([sample(0,3000000),sample(900,3100000),sample(1800,2900000)])
