import unittest
from pathlib import Path

from contract import CONTACTS, operations


class ContractTests(unittest.TestCase):
    def test_typed_requests_are_checked_by_method_and_path(self):
        code = b"""void f() {
          client.send(ApiRequest<Data>(path: '/api/v1/users/$userId', method: RestMethod.put));
          // client.send(ApiRequest<Data>(path: '/api/v1/stale', method: RestMethod.get));
        }"""
        self.assertEqual(
            list(operations(Path("client.dart"), code)), [("PUT", "/api/v1/users/{}")]
        )

    def test_unresolved_typed_path_cannot_silently_skip_the_check(self):
        with self.assertRaisesRegex(ValueError, "literal REST path"):
            list(
                operations(
                    CONTACTS,
                    b"void f() { client.send(ApiRequest<Data>(method: RestMethod.post, path: path)); }",
                )
            )

    def test_new_dynamic_streaming_endpoint_requires_contract_coverage(self):
        code = b"Future<void> f() async { await _dio.post<Data>(url); }"
        with self.assertRaisesRegex(ValueError, "literal REST path"):
            list(operations(Path("attachment.dart"), code))

    def test_unrelated_contact_method_cannot_reuse_the_profile_exception(self):
        code = b"class X { void other() { client.send(ApiRequest<Data>(method: RestMethod.get, path: path)); } }"
        with self.assertRaisesRegex(ValueError, "literal REST path"):
            list(operations(CONTACTS, code))

    def test_streaming_and_profile_helpers(self):
        code = b"""Future<void> f() async {
          final r = await _dio.get<Bytes>('/api/v1/attachments/${id}');
          return _profile('/api/v1/me/profile');
        }"""
        self.assertCountEqual(
            operations(CONTACTS, code),
            [("GET", "/api/v1/attachments/{}"), ("GET", "/api/v1/me/profile")],
        )
