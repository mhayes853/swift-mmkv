"""A directory of stores, and what can be done to its stores without opening them."""

from __future__ import annotations

import os
from ctypes import byref, c_bool, c_size_t
from dataclasses import dataclass
from typing import TYPE_CHECKING, Self, Unpack, final

from . import _raw
from ._configuration import Configuration, Options, StoreID, StrPath
from ._errors import check

if TYPE_CHECKING:
    from ._store import Store


def _c_path(path: StrPath) -> bytes:
    return _raw.c_string(os.fspath(path))


@final
@dataclass(frozen=True, slots=True, init=False)
class Directory(os.PathLike[str]):
    """A directory that holds the files of stores.

    Its methods work on the stores in it without opening them::

        directory = Directory("/var/lib/app/mmkv")
        directory.contains_store("session")   # False until the store is first opened
        directory.remove_store("session")

    A directory is a path and nothing more: making one touches no file, and two are equal
    when their paths are. It can be passed wherever a path is taken.

    A store that is open in this process cannot be removed, and a backup cannot be restored
    over it. A store is open from `swiftmmkv.open` until `Store.close`, even if every
    `Store` object over it has since been let go of.
    """

    #: The directory's path.
    path: str

    def __init__(self, path: StrPath, /) -> None:
        path = os.fspath(path)
        if not isinstance(path, str):
            raise TypeError("A directory's path is a str, or a path of one.")
        object.__setattr__(self, "path", path)

    @classmethod
    def temporary(cls) -> Self:
        """A new directory inside the system's temporary directory, for stores that do not
        need to last. Every call names a different one."""
        return cls(Configuration.temporary().directory)

    @property
    def _c_path(self) -> bytes:
        return _raw.c_string(self.path)

    def __fspath__(self) -> str:
        return self.path

    def open(self, **options: Unpack[Options]) -> Store:
        """Opens a store in this directory, as `swiftmmkv.open` does."""
        from ._store import open

        return open(self.path, **options)

    def contains_store(self, id: StoreID | str = StoreID.DEFAULT, /) -> bool:
        """Whether the directory holds a store with this identifier, which it does once the
        store has been opened."""
        return bool(_raw.swiftmmkv_directory_contains_store(self._c_path, _raw.c_string(id)))

    def is_store_valid(self, id: StoreID | str = StoreID.DEFAULT, /) -> bool:
        """Whether the store with this identifier has files whose contents match their
        checksum."""
        return bool(_raw.swiftmmkv_directory_is_store_valid(self._c_path, _raw.c_string(id)))

    def remove_store(self, id: StoreID | str = StoreID.DEFAULT, /) -> bool:
        """Deletes a store's files, and returns whether there were any.

        Raises `MMKVError` with `Status.STORE_IS_OPEN` if the store is open in this
        process. Close it first, or empty it with `Store.clear`.
        """
        removed = c_bool(False)
        check(
            _raw.swiftmmkv_directory_remove_store(self._c_path, _raw.c_string(id), byref(removed))
        )
        return removed.value

    def remove_all_stores(self) -> int:
        """Deletes the files of every store in the directory, and returns the number
        removed.

        Stores that are open in this process are left alone, and reported with an
        `MMKVError` with `Status.STORES_ARE_OPEN` once every other store has been removed.
        """
        count = c_size_t(0)
        check(_raw.swiftmmkv_directory_remove_all_stores(self._c_path, byref(count)))
        return count.value

    def back_up_store(self, id: StoreID | str, /, to: StrPath) -> bool:
        """Copies a store's files into the directory `to`, and returns whether there was a
        store to back up. Raises `MMKVError` if the files cannot be copied."""
        backed_up = c_bool(False)
        check(
            _raw.swiftmmkv_directory_back_up_store(
                self._c_path, _raw.c_string(id), _c_path(to), byref(backed_up)
            )
        )
        return backed_up.value

    def back_up_all_stores(self, to: StrPath, /) -> int:
        """Copies every store in the directory into the directory `to`, and returns the
        number backed up. Raises `MMKVError` with `Status.STORES_NOT_BACKED_UP` if some
        could not be, after the others were."""
        count = c_size_t(0)
        check(_raw.swiftmmkv_directory_back_up_all_stores(self._c_path, _c_path(to), byref(count)))
        return count.value

    def restore_store(self, id: StoreID | str, /, backup: StrPath) -> bool:
        """Overwrites a store with its copy in the directory `backup`, and returns whether
        `backup` held one. Raises `MMKVError` if the store cannot be overwritten, or with
        `Status.BACKUP_INVALID` if the copy does not match its checksum."""
        restored = c_bool(False)
        check(
            _raw.swiftmmkv_directory_restore_store(
                self._c_path, _raw.c_string(id), _c_path(backup), byref(restored)
            )
        )
        return restored.value

    def restore_all_stores(self, backup: StrPath, /) -> int:
        """Overwrites the stores in the directory with their copies in the directory
        `backup`, and returns the number restored. Raises `MMKVError` with
        `Status.STORES_NOT_RESTORED` if some could not be, after the others were."""
        count = c_size_t(0)
        check(
            _raw.swiftmmkv_directory_restore_all_stores(self._c_path, _c_path(backup), byref(count))
        )
        return count.value
