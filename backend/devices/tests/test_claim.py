"""Bundle contents and single consumption in the sequential case. The concurrent
case is test_claim_race.py."""

import base64
import uuid

import pytest
from django.utils import timezone

from api.app import wrap
from config.asgi import api_application
from conftest import AsgiClient
from devices.models import OneTimePrekey

from .conftest import make_device, stock_prekeys

pytestmark = pytest.mark.django_db(transaction=True)


def claim_url(user_id):
    return f"/api/v1/users/{user_id}/keys/claim"


def test_a_bundle_carries_the_public_x3dh_material(
    http, active_user, device, bearer, peer, peer_device
):
    stock_prekeys(peer_device, 1, start=5)

    response = http.post(claim_url(peer.id), json={}, headers=bearer(active_user, device))

    assert response.status_code == 200
    bundle = response.json()["bundles"][0]
    assert set(bundle) == {
        "device_id",
        "registration_id",
        "ik_pub",
        "spk_id",
        "spk_pub",
        "spk_sig",
        "cross_sig",
        "bundle_version",
        "otpk",
    }
    assert base64.b64decode(bundle["ik_pub"]) == bytes(peer_device.ik_pub)
    assert bundle["otpk"]["key_id"] == 5


def test_claiming_consumes_the_one_time_prekey(
    http, active_user, device, bearer, peer, peer_device
):
    stock_prekeys(peer_device, 1)

    http.post(claim_url(peer.id), json={}, headers=bearer(active_user, device))

    assert OneTimePrekey.objects.filter(device=peer_device).count() == 0


def test_an_empty_pool_yields_a_bundle_without_an_otpk(
    http, active_user, device, bearer, peer, peer_device
):
    """The otpk field is absent when the pool is empty: the client handles that per
    protocol, and the server neither errors nor fabricates a key."""
    response = http.post(claim_url(peer.id), json={}, headers=bearer(active_user, device))

    assert response.status_code == 200
    bundle = response.json()["bundles"][0]
    assert "otpk" not in bundle
    assert bundle["ik_pub"]  # the rest of the bundle is still served


def test_a_multi_device_claim_consumes_exactly_the_keys_it_served(
    http, active_user, device, bearer, peer, peer_device
):
    """One claim is one transaction with one delete for the whole batch, so the
    delete has to name the rows by primary key. Naming them by the device set and
    the key-id set instead is a cross product, and it destroys a key that another
    device happened to number the same and that this call never handed out."""
    other = make_device(peer, registration_id=557)
    stock_prekeys(peer_device, 2, start=1)  # key ids 1, 2
    stock_prekeys(other, 2, start=2)  # key ids 2, 3

    bundles = http.post(
        claim_url(peer.id), json={}, headers=bearer(active_user, device)
    ).json()["bundles"]

    served = {b["device_id"]: b["otpk"]["key_id"] for b in bundles}
    assert served == {str(peer_device.id): 1, str(other.id): 2}
    left = {(str(row.device_id), row.key_id) for row in OneTimePrekey.objects.all()}
    assert left == {(str(peer_device.id), 2), (str(other.id), 3)}


def test_each_claim_takes_a_different_prekey(
    http, active_user, device, bearer, peer, peer_device
):
    stock_prekeys(peer_device, 3)
    headers = bearer(active_user, device)

    seen = [
        http.post(claim_url(peer.id), json={}, headers=headers).json()["bundles"][0][
            "otpk"
        ]["key_id"]
        for _ in range(3)
    ]

    assert sorted(seen) == [0, 1, 2]
    assert OneTimePrekey.objects.filter(device=peer_device).count() == 0


def test_device_ids_narrows_the_claim(
    http, active_user, device, bearer, peer, peer_device
):
    other = make_device(peer, registration_id=556)

    response = http.post(
        claim_url(peer.id),
        json={"device_ids": [str(other.id)]},
        headers=bearer(active_user, device),
    )

    returned = {b["device_id"] for b in response.json()["bundles"]}
    assert returned == {str(other.id)}


def test_an_explicit_empty_device_id_list_claims_nothing(
    http, active_user, device, bearer, peer, peer_device
):
    """Treating `[]` as "all" would silently burn a one-time prekey on every device."""
    stock_prekeys(peer_device, 1)

    response = http.post(
        claim_url(peer.id),
        json={"device_ids": []},
        headers=bearer(active_user, device),
    )

    assert response.json()["bundles"] == []
    assert OneTimePrekey.objects.filter(device=peer_device).count() == 1


def test_a_malformed_device_id_is_a_400_not_a_500(
    http, active_user, device, bearer, peer, peer_device
):
    """An unparsed value reaching a uuid column raises Django's ValidationError,
    which no handler below the route would turn into anything but a 500."""
    response = http.post(
        claim_url(peer.id),
        json={"device_ids": ["not-a-uuid"]},
        headers=bearer(active_user, device),
    )

    assert response.status_code == 400
    assert response.json()["code"] == "invalid_request"


def test_a_json_array_body_is_a_400_not_a_500(http, active_user, device, bearer, peer):
    response = http.post(
        claim_url(peer.id), json=["nope"], headers=bearer(active_user, device)
    )

    assert response.status_code == 400


def test_revoked_devices_are_not_claimable(
    http, active_user, device, bearer, peer, peer_device
):
    stock_prekeys(peer_device, 1)
    peer_device.revoked_date = timezone.now().date()
    peer_device.save(update_fields=["revoked_date"])

    response = http.post(claim_url(peer.id), json={}, headers=bearer(active_user, device))

    assert response.json()["bundles"] == []
    assert OneTimePrekey.objects.filter(device=peer_device).count() == 1


def test_a_deactivated_users_devices_are_not_claimable(
    http, active_user, device, bearer, peer, peer_device
):
    peer.is_active = False
    peer.save(update_fields=["is_active"])

    response = http.post(claim_url(peer.id), json={}, headers=bearer(active_user, device))

    assert response.json()["bundles"] == []


def test_claiming_a_users_own_devices_is_normal(http, active_user, device, bearer):
    """Self-sync: a user claims their own other devices to start a session."""
    mine = make_device(active_user, registration_id=77)
    stock_prekeys(mine, 1)

    response = http.post(
        claim_url(active_user.id),
        json={"device_ids": [str(mine.id)]},
        headers=bearer(active_user, device),
    )

    assert response.json()["bundles"][0]["device_id"] == str(mine.id)


def test_an_anonymous_claim_is_rejected(http, peer, peer_device):
    assert http.post(claim_url(peer.id), json={}).status_code == 401


def test_an_unknown_or_foreign_device_id_yields_no_bundle_and_no_error(
    http, active_user, device, bearer, peer, peer_device
):
    """`device_ids` narrows a filter that is already scoped to the account in the
    path, so an id from somewhere else selects nothing. Answering 404 instead would
    confirm which ids exist to anyone who can guess one."""
    stock_prekeys(peer_device, 1)

    response = http.post(
        claim_url(peer.id),
        json={"device_ids": [str(uuid.uuid4()), str(device.id)]},
        headers=bearer(active_user, device),
    )

    assert response.status_code == 200
    assert response.json()["bundles"] == []
    assert OneTimePrekey.objects.filter(device=peer_device).count() == 1


def test_the_bundles_come_back_in_device_id_order(
    http, active_user, device, bearer, peer, peer_device
):
    """A stable order across polls: a client fanning a message out diffs the set it
    was handed, and an arbitrary order looks like churn that never happened."""
    others = [make_device(peer, registration_id=560 + i) for i in range(4)]
    expected = sorted(str(row.id) for row in [peer_device, *others])

    bundles = http.post(
        claim_url(peer.id), json={}, headers=bearer(active_user, device)
    ).json()["bundles"]

    assert [bundle["device_id"] for bundle in bundles] == expected


def test_a_second_claim_on_an_emptied_pool_still_serves_the_rest_of_the_bundle(
    http, active_user, device, bearer, peer, peer_device
):
    """A claim is not idempotent — it consumes — but running out is not an error:
    the X3DH bundle without a one-time prekey is still a usable bundle, and the
    client is the party that decides what a missing `otpk` means."""
    stock_prekeys(peer_device, 1, start=9)
    headers = bearer(active_user, device)

    first = http.post(claim_url(peer.id), json={}, headers=headers).json()["bundles"][0]
    second = http.post(claim_url(peer.id), json={}, headers=headers).json()["bundles"][0]

    assert first["otpk"]["key_id"] == 9
    assert "otpk" not in second
    assert second["ik_pub"] == first["ik_pub"]
    assert second["spk_id"] == first["spk_id"]
    assert second["registration_id"] == first["registration_id"]


def test_a_claim_that_names_only_foreign_devices_consumes_nothing(
    http, active_user, device, bearer, peer, peer_device
):
    """The narrowing runs inside the same query as the ownership predicate, so a
    caller cannot spend another account's one-time keys by naming them."""
    mine = make_device(active_user, registration_id=78)
    stock_prekeys(mine, 2)
    stock_prekeys(peer_device, 2)

    response = http.post(
        claim_url(peer.id),
        json={"device_ids": [str(mine.id)]},
        headers=bearer(active_user, device),
    )

    assert response.json()["bundles"] == []
    assert OneTimePrekey.objects.filter(device=mine).count() == 2
    assert OneTimePrekey.objects.filter(device=peer_device).count() == 2


def test_claim_accepts_above_json_cap_and_rejects_above_batch_cap_or_neighbor(
    http, settings, active_user, device, bearer, peer, peer_device
):
    stock_prekeys(peer_device, 1, start=12)
    headers = bearer(active_user, device)
    above_json = b"{}".ljust(settings.BODY_CAP_JSON_BYTES + 1)

    neighbor = http.post(
        f"{claim_url(peer.id)}/extra",
        content=above_json,
        headers={**headers, "Content-Type": "application/json"},
    )
    accepted = http.post(
        claim_url(peer.id),
        content=above_json,
        headers={**headers, "Content-Type": "application/json"},
    )

    assert neighbor.status_code == 404
    assert neighbor.json()["code"] == "not_found"
    assert accepted.status_code == 200
    assert accepted.json()["bundles"][0]["otpk"]["key_id"] == 12

    stock_prekeys(peer_device, 1, start=13)
    settings.BODY_CAP_BATCH_BYTES = 64
    capped = AsgiClient(wrap(api_application), api_application)

    above_batch = capped.post(
        claim_url(peer.id),
        json={"device_ids": [str(peer_device.id), str(device.id)]},
        headers=headers,
    )

    assert above_batch.status_code == 413
    assert above_batch.json()["code"] == "payload_too_large"
    assert OneTimePrekey.objects.filter(device=peer_device).count() == 1
