// should fail: validate
// extra credit: union
/* You can't declare a union with an incomplete member type */
struct s;
union u {
    struct s bad_struct;
};

int main(void){
    return 0;
}