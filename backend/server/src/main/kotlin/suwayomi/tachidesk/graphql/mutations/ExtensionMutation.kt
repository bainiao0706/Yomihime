@file:Suppress("RedundantNullableReturnType", "unused")

package suwayomi.tachidesk.graphql.mutations

import com.expediagroup.graphql.generator.annotations.GraphQLDescription
import com.expediagroup.graphql.generator.annotations.GraphQLIgnore
import eu.kanade.tachiyomi.source.local.LocalSource
import io.javalin.http.UploadedFile
import org.jetbrains.exposed.v1.core.eq
import org.jetbrains.exposed.v1.core.inList
import org.jetbrains.exposed.v1.core.neq
import org.jetbrains.exposed.v1.jdbc.selectAll
import org.jetbrains.exposed.v1.jdbc.transactions.transaction
import suwayomi.tachidesk.graphql.directives.RequireAuth
import suwayomi.tachidesk.graphql.directives.RequirePermissions
import suwayomi.tachidesk.graphql.types.ExtensionStoreType
import suwayomi.tachidesk.graphql.types.ExtensionType
import suwayomi.tachidesk.manga.impl.extension.Extension
import suwayomi.tachidesk.manga.impl.extension.ExtensionsList
import suwayomi.tachidesk.manga.impl.extension.ExtensionJar
import suwayomi.tachidesk.manga.model.table.ExtensionStoreTable
import suwayomi.tachidesk.manga.model.table.ExtensionTable
import suwayomi.tachidesk.server.JavalinSetup.future
import suwayomi.tachidesk.server.user.ForbiddenException
import suwayomi.tachidesk.server.user.UserPermission
import suwayomi.tachidesk.server.user.hasPermission
import java.util.concurrent.CompletableFuture
import kotlin.io.path.name

class ExtensionMutation {
    data class ConvertApkToJarInput(
        val clientMutationId: String? = null,
        val extensionFile: UploadedFile,
    )

    data class ExportExtensionJarInput(
        val clientMutationId: String? = null,
        val pkgName: String,
    )

    data class JarInstallPayload(
        val extension: ExtensionType,
        val jarFileName: String,
        val jarPath: String,
        val sha256: String,
        val sourceCount: Int,
        val diagnostics: List<String>,
    )

    data class JarExportPayload(
        val jarFileName: String,
        val downloadUrl: String,
        val sha256: String,
    )

    @RequireAuth
    @RequirePermissions(UserPermission.INSTALL_EXTERNAL_EXTENSIONS)
    fun convertAndInstallApkAsJar(input: ConvertApkToJarInput): CompletableFuture<JarInstallPayload> = future {
        Extension.convertAndInstallApkAsJar(input.extensionFile.content(), input.extensionFile.filename()) { installed ->
            val extension = transaction {
                ExtensionType(ExtensionTable.selectAll().where { ExtensionTable.pkgName eq installed.pkgName }.first())
            }
            val fileName = installed.jar.name
            val jarPath = installed.jar.toAbsolutePath().normalize().toString()
            JarInstallPayload(
                extension, fileName, jarPath, ExtensionJar.sha256(installed.jar), installed.sourceCount, installed.diagnostics,
            )
        }
    }

    @RequireAuth
    @RequirePermissions(UserPermission.INSTALL_EXTERNAL_EXTENSIONS)
    fun exportExtensionJar(input: ExportExtensionJarInput): CompletableFuture<JarExportPayload> = future {
        Extension.withInstalledJar(input.pkgName) { jar ->
            JarExportPayload(jar.name, "/api/v1/extension/jar/${ExtensionJar.encodeFileName(jar.name)}", ExtensionJar.sha256(jar))
        }
    }

    data class UpdateExtensionPatch(
        val install: Boolean? = null,
        val update: Boolean? = null,
        val uninstall: Boolean? = null,
    )

    data class UpdateExtensionPayload(
        val clientMutationId: String?,
        val extension: ExtensionType?,
    )

    data class UpdateExtensionInput(
        val clientMutationId: String? = null,
        val id: String,
        val patch: UpdateExtensionPatch,
    )

    data class UpdateExtensionsPayload(
        val clientMutationId: String?,
        val extensions: List<ExtensionType>,
    )

    data class UpdateExtensionsInput(
        val clientMutationId: String? = null,
        val ids: List<String>,
        val patch: UpdateExtensionPatch,
    )

    private suspend fun updateExtensions(
        ids: List<String>,
        patch: UpdateExtensionPatch,
    ) {
        val extensions =
            transaction {
                ExtensionTable
                    .selectAll()
                    .where { ExtensionTable.pkgName inList ids }
                    .map { ExtensionType(it) }
            }

        if (patch.update == true) {
            extensions.filter { it.hasUpdate }.forEach {
                Extension.updateExtension(it.pkgName)
            }
        }

        if (patch.install == true) {
            extensions.filterNot { it.isInstalled }.forEach {
                Extension.installExtension(it.pkgName)
            }
        }

        if (patch.uninstall == true) {
            extensions.filter { it.isInstalled }.forEach {
                Extension.uninstallExtension(it.pkgName)
            }
        }
    }

    private fun checkUpdatePermissions(
        permissions: List<UserPermission>,
        patch: UpdateExtensionPatch,
    ) {
        if (patch.install == true && !permissions.hasPermission(UserPermission.INSTALL_EXTENSIONS)) {
            throw ForbiddenException()
        }

        if (patch.uninstall == true && !permissions.hasPermission(UserPermission.UNINSTALL_EXTENSIONS)) {
            throw ForbiddenException()
        }
    }

    @RequireAuth
    fun updateExtension(
        @GraphQLIgnore
        permissions: List<UserPermission>,
        input: UpdateExtensionInput,
    ): CompletableFuture<UpdateExtensionPayload?> {
        val (clientMutationId, id, patch) = input

        checkUpdatePermissions(permissions, patch)

        return future {
            updateExtensions(listOf(id), patch)

            val extension =
                transaction {
                    ExtensionTable
                        .selectAll()
                        .where { ExtensionTable.pkgName eq id }
                        .firstOrNull()
                        ?.let { ExtensionType(it) }
                }

            UpdateExtensionPayload(
                clientMutationId = clientMutationId,
                extension = extension,
            )
        }
    }

    @RequireAuth
    fun updateExtensions(
        @GraphQLIgnore
        permissions: List<UserPermission>,
        input: UpdateExtensionsInput,
    ): CompletableFuture<UpdateExtensionsPayload?> {
        val (clientMutationId, ids, patch) = input

        checkUpdatePermissions(permissions, patch)

        return future {
            updateExtensions(ids, patch)

            val extensions =
                transaction {
                    ExtensionTable
                        .selectAll()
                        .where { ExtensionTable.pkgName inList ids }
                        .map { ExtensionType(it) }
                }

            UpdateExtensionsPayload(
                clientMutationId = clientMutationId,
                extensions = extensions,
            )
        }
    }

    data class FetchExtensionsInput(
        val clientMutationId: String? = null,
    )

    data class ExtensionStoreFetchError(
        val indexUrl: String,
        @GraphQLDescription("The failed refresh step, either METADATA or EXTENSION_LIST")
        val stage: String,
        val message: String,
    )

    data class FetchExtensionsPayload(
        val clientMutationId: String?,
        val extensions: List<ExtensionType>,
        val extensionStores: List<ExtensionStoreType>,
        val storeErrors: List<ExtensionStoreFetchError>,
    )

    @RequireAuth
    fun fetchExtensions(
        @GraphQLIgnore
        permissions: List<UserPermission>,
        input: FetchExtensionsInput,
    ): CompletableFuture<FetchExtensionsPayload?> {
        val (clientMutationId) = input

        return future {
            val storeErrors = ExtensionsList.fetchExtensions()

            val extensions =
                transaction {
                    val query =
                        ExtensionTable
                            .selectAll()
                            .where { ExtensionTable.name neq LocalSource.EXTENSION_NAME }

                    // hide NSFW extensions from users without the NSFW permission
                    // if (!permissions.hasPermission(UserPermission.ACCESS_NSFW)) {
                    //     query.andWhere { ExtensionTable.contentWarning less ContentWarning.MIXED.ordinal }
                    // }

                    query.map { ExtensionType(it) }
                }

            val extensionStores =
                transaction {
                    ExtensionStoreTable
                        .selectAll()
                        .map { ExtensionStoreType(it) }
                }

            FetchExtensionsPayload(
                clientMutationId = clientMutationId,
                extensions = extensions,
                extensionStores = extensionStores,
                storeErrors = storeErrors.map { ExtensionStoreFetchError(it.indexUrl, it.stage.name, it.message) },
            )
        }
    }

    data class InstallExternalExtensionInput(
        val clientMutationId: String? = null,
        val extensionFile: UploadedFile,
    )

    data class InstallExternalExtensionPayload(
        val clientMutationId: String?,
        val extension: ExtensionType,
    )

    @RequireAuth
    @RequirePermissions(UserPermission.INSTALL_EXTERNAL_EXTENSIONS)
    fun installExternalExtension(input: InstallExternalExtensionInput): CompletableFuture<InstallExternalExtensionPayload?> {
        val (clientMutationId, extensionFile) = input

        return future {
            val pkgName = Extension.installExternalExtension(extensionFile.content(), extensionFile.filename())

            val dbExtension =
                transaction { ExtensionTable.selectAll().where { ExtensionTable.pkgName eq pkgName }.first() }

            InstallExternalExtensionPayload(
                clientMutationId,
                extension = ExtensionType(dbExtension),
            )
        }
    }
}
