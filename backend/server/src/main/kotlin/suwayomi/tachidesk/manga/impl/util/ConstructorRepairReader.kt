package suwayomi.tachidesk.manga.impl.util

import com.googlecode.d2j.Method
import com.googlecode.d2j.node.DexFileNode
import com.googlecode.d2j.node.insn.ConstStmtNode
import com.googlecode.d2j.node.insn.FieldStmtNode
import com.googlecode.d2j.node.insn.MethodStmtNode
import com.googlecode.d2j.node.insn.TypeStmtNode
import com.googlecode.d2j.reader.BaseDexFileReader
import com.googlecode.d2j.reader.Op
import com.googlecode.d2j.visitors.DexFileVisitor
import org.objectweb.asm.Opcodes

/**
 * R8 can inline an empty constructor down to new-instance T / Object.<init>.
 * dex2jar derives NEW from the invocation owner, losing T. Restore the pair
 * before IR construction, across labels and argument loads that preserve the receiver.
 */
internal class ConstructorRepairReader(
    private val reader: BaseDexFileReader,
) : BaseDexFileReader by reader {
    var repairs = 0
        private set

    override fun accept(visitor: DexFileVisitor, config: Int) {
        val file = DexFileNode()
        reader.accept(file, config)
        val classes = file.clzs.associateBy { it.className }
        val required = mutableMapOf<Method, Method>()
        for (cls in file.clzs) {
            for (method in cls.methods.orEmpty()) {
                val statements = method.codeNode?.stmts ?: continue
                var allocation: TypeStmtNode? = null
                for ((index, instruction) in statements.withIndex()) {
                    val op = instruction.op ?: continue // labels and debug positions
                    if (instruction is ConstStmtNode && instruction.a != allocation?.a) continue
                    if (instruction is FieldStmtNode && op == Op.SGET_OBJECT && instruction.a != allocation?.a) continue
                    val previous = allocation
                    allocation = (instruction as? TypeStmtNode)?.takeIf { op == Op.NEW_INSTANCE }
                    if (previous == null || instruction !is MethodStmtNode) continue
                    if (op != Op.INVOKE_DIRECT && op != Op.INVOKE_DIRECT_RANGE) continue
                    val base = instruction.method
                    if (instruction.args.firstOrNull() != previous.a || base.name != "<init>") continue
                    if (previous.type == base.owner) continue
                    // R8 can also inline through a constructor-less intermediate
                    // superclass. Each JVM constructor must call its direct parent.
                    val chain = linkedMapOf<Method, Method>()
                    var constructor = Method(previous.type, "<init>", base.proto)
                    while (constructor.owner != base.owner) {
                        val target = classes[constructor.owner] ?: break
                        if (constructor in chain || target.methods.orEmpty().any { it.method.name == "<init>" }) break
                        val parent = Method(target.superClass ?: break, "<init>", base.proto)
                        chain[constructor] = parent
                        constructor = parent
                    }
                    if (constructor != base) continue
                    required.putAll(chain)
                    val restored = chain.keys.first()
                    statements[index] = MethodStmtNode(op, instruction.args, restored)
                    repairs++
                }
            }
        }
        for ((constructor, base) in required) {
            val args = 1 + base.parameterTypes.sumOf { if (it == "J" || it == "D") 2L else 1L }.toInt()
            classes.getValue(constructor.owner).visitMethod(Opcodes.ACC_PUBLIC, constructor).apply {
                visitCode().apply {
                    visitRegister(args)
                    val invoke = if (args > 5) Op.INVOKE_DIRECT_RANGE else Op.INVOKE_DIRECT
                    visitMethodStmt(invoke, IntArray(args) { it }, base)
                    visitStmt0R(Op.RETURN_VOID)
                    visitEnd()
                }
                visitEnd()
            }
        }
        file.accept(visitor)
    }
}
