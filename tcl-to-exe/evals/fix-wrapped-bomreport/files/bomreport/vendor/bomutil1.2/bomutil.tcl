# bomutil -- in-house BOM helpers.
namespace eval bomutil {}
# " r12 " -> "R12"
proc bomutil::normRef {ref} {
    return [string toupper [string trim $ref]]
}
package provide bomutil 1.2
