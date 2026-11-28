from pathlib import Path
from tempfile import TemporaryDirectory
import unittest

from mujoco_pick_place.pico_teleop.commission import RawCalibration
from mujoco_pick_place.pico_teleop.controller import TeleopController
from mujoco_pick_place.pico_teleop.real import PhysicalArm
from mujoco_pick_place.pico_teleop.simulation import SimulationArm
from mujoco_pick_place.pico_teleop.timing import clock
from mujoco_pick_place.pico_teleop.virtual import VirtualBus
from mujoco_pick_place.so101.calibration import JOINT_NAMES


class FirstRunTests(unittest.TestCase):
    @staticmethod
    def wait_for(predicate):
        deadline = clock.monotonic() + 2
        while clock.monotonic() < deadline:
            if predicate():
                return
            clock.sleep(.01)
        raise AssertionError("Timed out waiting for virtual servo feedback")

    def test_single_file_import_then_first_a_arms(self):
        signature = dict(board="first-run-test", models=[777] * 6, offsets=[0] * 6)
        limits = [[650, 3446]] * 5 + [[1900, 3000]]
        servo_data = dict(schema=1, signature=signature, supply_version="12V",
                          zero_counts=[2048] * 5, signs=[1] * 5, raw_bounds=limits[:5],
                          gripper_closed=1900, gripper_open=3000, pose_verified=True,
                          directions_verified=True, workcell_verified=True)
        model = SimulationArm()
        initial = RawCalibration(servo_data, signature, model.limits).encode(model.read())
        bus = VirtualBus(servo_data, initial)
        bus.raw_limits = limits
        rows = {name: dict(id=i, drive_mode=0, homing_offset=0, range_min=low, range_max=high)
                for i, (name, (low, high)) in enumerate(zip(JOINT_NAMES, limits), 1)}

        with TemporaryDirectory() as directory:
            folder = Path(directory)
            arm = PhysicalArm(folder / "calibration.json", bus, folder / "reference.json")
            self.addCleanup(arm.close)
            arm.runtime_dir = folder
            controller = TeleopController(arm)
            controller.attach("first-run")
            controller.set_mode("pose")
            self.wait_for(lambda: arm.worker.snapshot())
            self.assertIsNone(arm.profile)

            arm.control("cal_import", {"calibration": rows})
            controller.tick(clock.monotonic(), .02)
            self.assertTrue(arm.profile_path.is_file())
            self.assertTrue(arm.reference_path.is_file())
            self.assertIsNotNone(arm.workspace_entry)
            self.assertIsNone(arm.worker.enable_request)
            self.assertEqual(bus.torque, [0] * 6)
            self.assertTrue(controller.control_reference.pending)

            arm.control("hardware_enable", {"workcell_verified": True})
            def ready():
                arm.poll()
                controller.tick(clock.monotonic(), .02)
                return arm.ready and arm.workspace_entry.state == "ready"
            self.wait_for(ready)

            for sequence, pressed in enumerate((False, True), 1):
                now = clock.monotonic()
                controller.clock.bounds = (0., 0.)
                controller.clock.updated_at = now
                controller.ingest(dict(type="frame", session_id="first-run", seq=sequence,
                    client_time_ms=now * 1000, space_epoch=0, reference_space="local-floor",
                    mode="immersive-ar", visible=True, right=dict(valid=True, emulated=False,
                    position=[.2, 1., -.3], orientation=[0., 0., 0., 1.], grip=0., trigger=0.,
                    precision=False, stop=False, arm=pressed)), now)

            self.assertTrue(controller.armed, controller.reason)
            self.assertFalse(controller.control_reference.pending)
            self.assertFalse(controller.engaged)
